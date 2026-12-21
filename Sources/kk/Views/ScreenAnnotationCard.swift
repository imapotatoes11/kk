import AppKit
import MarkdownView
import SwiftUI

/// Stands in for a ```kk-annotate block: the marks' status and controls instead of raw JSON.
struct ScreenAnnotationCard: View {
    let code: String
    @ObservedObject var store: AIAnnotationStore
    @Environment(\.kkMarkdownStreaming) private var isStreaming
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previewing = false
    @State private var showJSON = false

    private var entry: AIAnnotationStore.Entry? { store.entry(forCode: code) }
    private var parsed: [AIAnnotation]? { AIAnnotationParser.parse(code) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isStreaming {
                progress("Preparing screen marks…")
            } else if let entry {
                if case .checking(let pass) = entry.phase {
                    progress(pass > 1 ? "Rechecking placement…" : "Checking placement on your screen…")
                } else {
                    ready(entry)
                }
            } else if let parsed, !parsed.isEmpty {
                summary(count: parsed.count, detail: "These marks have no screen capture to place them on.")
            } else {
                unreadable
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Screen marks")
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ThinkingGlyph().frame(width: 20, height: 16)
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func ready(_ entry: AIAnnotationStore.Entry) -> some View {
        let visible = store.visibleMessageID == entry.messageID
        let staleHoverEnabled = store.showStaleMarksOnOriginalScreenshot && store.isStale(entry.messageID) && !entry.images.isEmpty
        if entry.marks.isEmpty {
            unreadable
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "scope").foregroundStyle(Color.accentColor)
                    Text(title(entry, visible: visible)).font(.system(size: 12, weight: .medium))
                    verificationBadge(entry.phase)
                    Spacer(minLength: 6)
                    Button(visible ? "Hide" : "Show on Screen") { visible ? store.hide() : store.show(entry.messageID) }
                        .disabled(entry.displays.isEmpty)
                        .help(visible ? "Remove the marks from your screen" : "Draw the marks over your screen again")
                    Button("Preview") { previewing = true }
                        .disabled(entry.images.isEmpty)
                        .help("See the marks on the screen capture that was sent")
                        .popover(isPresented: $previewing, arrowEdge: .bottom) {
                            ScreenAnnotationPreview(entry: entry, marks: store.displayMarks(entry), markStyle: store.markStyle)
                        }
                }
                .controlSize(.small)
                .buttonStyle(.borderless)
                let labeled = store.displayMarks(entry).filter { $0.chipText != nil || $0.step != nil }
                if !labeled.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(labeled.sorted { ($0.step ?? 100) < ($1.step ?? 100) }) { mark in
                                chip(mark, messageID: entry.messageID, visible: visible, staleHoverEnabled: staleHoverEnabled)
                            }
                        }
                    }
                    .scrollIndicators(.never)
                }
                if visible && store.occluded {
                    HStack(spacing: 8) {
                        Label("Some marks are behind kk.", systemImage: "rectangle.on.rectangle")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                        Button("Peek") { store.peek() }
                            .buttonStyle(.link).font(.system(size: 11))
                            .help("Fade kk for a moment. You can also hold Option.")
                    }
                }
                if let notice = store.notice, visible || store.visibleMessageID == nil {
                    Label(notice, systemImage: "exclamationmark.triangle")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                guard staleHoverEnabled else { return }
                store.setCardHover(entry.messageID, hovering: hovering)
            }
            .onChange(of: staleHoverEnabled) { _, enabled in
                if !enabled { store.setCardHover(entry.messageID, hovering: false) }
            }
        }
    }

    private func title(_ entry: AIAnnotationStore.Entry, visible: Bool) -> String {
        let count = entry.marks.count == 1 ? "1 mark" : "\(entry.marks.count) marks"
        return visible ? "\(count) on your screen" : count
    }

    @ViewBuilder private func verificationBadge(_ phase: AIAnnotationStore.Phase) -> some View {
        switch phase {
        case .ready(.verified):
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary).help("The model checked these marks on your capture.")
                .accessibilityLabel("Placement checked")
        case .ready(.corrected):
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary).help("The model checked and adjusted these marks on your capture.")
                .accessibilityLabel("Placement checked and adjusted")
        case .ready(.unverified(let reason)):
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary).help("Placement wasn't checked. \(reason)")
                .accessibilityLabel("Placement not checked")
        default:
            EmptyView()
        }
    }

    private func chip(_ mark: AIAnnotation, messageID: UUID, visible: Bool, staleHoverEnabled: Bool) -> some View {
        let interactive = visible || staleHoverEnabled
        return HStack(spacing: 5) {
            chipIcon(mark)
            if let step = mark.step { Text("\(step)").font(.system(size: 11, weight: .bold)).monospacedDigit() }
            if let text = mark.chipText { Text(text).font(.system(size: 11)).lineLimit(1).truncationMode(.tail).frame(maxWidth: 180) }
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(Color.primary.opacity(store.isHighlighted(mark.id) && interactive ? 0.14 : 0.06), in: Capsule())
        .onHover { hovering in
            guard interactive else { return }
            store.highlight(hovering ? mark.id : nil, messageID: messageID)
        }
        .help(visible ? "Highlight this mark on screen" : (staleHoverEnabled ? "Show this mark on the original screenshot" : (mark.chipText ?? "")))
    }

    @ViewBuilder private func chipIcon(_ mark: AIAnnotation) -> some View {
        switch mark.shape {
        case .check:
            Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(mark.paint.color)
        case .cross:
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(mark.paint.color)
        case .text:
            Image(systemName: "text.bubble.fill").font(.system(size: 9)).foregroundStyle(mark.paint.color)
        default:
            Circle().fill(mark.paint.color).frame(width: 8, height: 8)
        }
    }

    private var unreadable: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("Couldn't read these screen marks.", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                Button(showJSON ? "Hide Details" : "Details") { showJSON.toggle() }
                    .buttonStyle(.link).font(.system(size: 11))
            }
            if showJSON { CodeBlockView(code: code, language: "json", showsHeader: false) }
        }
    }

    private func summary(count: Int, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(count == 1 ? "1 screen mark" : "\(count) screen marks", systemImage: "scope").font(.system(size: 12, weight: .medium))
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }
}

/// The marks drawn on the capture that was sent: always accurate, even after the screen changed.
struct ScreenAnnotationPreview: View {
    let entry: AIAnnotationStore.Entry
    /// The marks in the colors they're drawn in.
    let marks: [AIAnnotation]
    var markStyle = ScreenMarkStyle()
    @State private var images: [(display: Int, image: NSImage)]?

    var body: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let padding: CGFloat = 14
        let maxWidth = min(720, screen.width * 0.6)
        let viewportHeight = min(screen.height * 0.7, maxWidth * 0.75 + 2 * padding)
        let maxImageHeight = viewportHeight - 2 * padding
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let images {
                    if images.isEmpty {
                        Text("Screen preview unavailable.").foregroundStyle(.secondary)
                    }
                    ForEach(images, id: \.display) { index, image in
                        if images.count > 1 {
                            Text(entry.displays.indices.contains(index) ? entry.displays[index].name : "Display \(index + 1)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        let scale = min(maxWidth / image.size.width, maxImageHeight / image.size.height)
                        Image(nsImage: image)
                            .resizable()
                            .frame(width: image.size.width * scale, height: image.size.height * scale)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .accessibilityLabel("Screen capture with the model's marks")
                    }
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: maxWidth, alignment: .leading)
            .padding(padding)
        }
        // The popover takes its initial size before the rendered captures are available.
        .frame(width: maxWidth + 2 * padding, height: viewportHeight)
        .task {
            images = entry.images.indices.compactMap { index in
                let shown = marks.filter { $0.display == index }
                guard !shown.isEmpty, let image = ImageProcessor.cgImage(from: entry.images[index]),
                      let drawn = AIAnnotationRenderer.preview(shown, on: image,
                        displayWidth: entry.displays.indices.contains(index) ? entry.displays[index].frame.width : nil, markStyle: markStyle) else { return nil }
                return (index, NSImage(cgImage: drawn, size: NSSize(width: drawn.width, height: drawn.height)))
            }
        }
    }
}
