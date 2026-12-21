import AppKit
import Markdown
import MarkdownView
import os
import SwiftMath
import SwiftUI

// MARK: - Inline Code & Annotation Link Styling

/// Resolved colors for inline code spans: slightly lighter and less saturated than raw accent tint.
struct KKInlineCodePalette: Equatable, Sendable {
    let foreground: Color
    let background: Color

    static func resolve(accent: NSColor?, colorScheme: ColorScheme) -> KKInlineCodePalette {
        let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        var resolvedNS = accent ?? NSColor.controlAccentColor
        appearance?.performAsCurrentDrawingAppearance {
            resolvedNS = (accent ?? NSColor.controlAccentColor).usingColorSpace(.sRGB) ?? resolvedNS
        }
        let srgb = resolvedNS.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0.5, green: 0.35, blue: 0.8, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        srgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)

        if s < 0.05 {
            // Neutral / graphite accent: keep a clean subtle gray highlight.
            if colorScheme == .dark {
                return KKInlineCodePalette(
                    foreground: Color.white.opacity(0.92),
                    background: Color.white.opacity(0.11)
                )
            } else {
                return KKInlineCodePalette(
                    foreground: Color.primary.opacity(0.88),
                    background: Color.primary.opacity(0.065)
                )
            }
        }

        if colorScheme == .dark {
            let bg = NSColor(
                hue: h,
                saturation: s * 0.68,
                brightness: min(1.0, max(0.72, b * 1.12)),
                alpha: 0.13
            )
            let fg = NSColor(
                hue: h,
                saturation: s * 0.45,
                brightness: min(1.0, max(0.88, b * 1.25)),
                alpha: 1.0
            )
            return KKInlineCodePalette(foreground: Color(nsColor: fg), background: Color(nsColor: bg))
        } else {
            let bg = NSColor(
                hue: h,
                saturation: s * 0.65,
                brightness: min(1.0, b * 1.08),
                alpha: 0.07
            )
            let fg = NSColor(
                hue: h,
                saturation: s * 0.70,
                brightness: min(0.72, b * 0.85),
                alpha: 1.0
            )
            return KKInlineCodePalette(foreground: Color(nsColor: fg), background: Color(nsColor: bg))
        }
    }
}

struct KKInlineCodeAttribute: TextAttribute {}

struct KKMarkLinkAttribute: TextAttribute, Hashable {
    let linkKey: String
    let markIDs: [String]
    let color: AIAnnotationColoring.RGB
    let marksVisible: Bool
}

// MARK: - Hit-Test Map for Inline Mark Links

final class KKInlineHitMap: @unchecked Sendable {
    struct Slice: Equatable, Sendable {
        let linkKey: String
        let markIDs: [String]
        let rect: CGRect
    }

    private let lock = OSAllocatedUnfairLock(initialState: [Slice]())

    func update(_ slices: [Slice]) {
        lock.withLock { $0 = slices }
    }

    func slice(at point: CGPoint) -> Slice? {
        lock.withLock { slices in
            // Allow a small vertical tolerance so hovering the dotted underline itself triggers.
            slices.first { $0.rect.insetBy(dx: -2, dy: -3).contains(point) }
        }
    }

    func allSlices() -> [Slice] {
        lock.withLock { $0 }
    }
}

// MARK: - Custom TextRenderer

struct KKInlineTextRenderer: TextRenderer {
    let inlineCodeBackground: Color
    let hoveredLinkKey: String?
    let colorScheme: ColorScheme
    let hitMap: KKInlineHitMap

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 1, leading: 2, bottom: 3, trailing: 2)
    }

    func draw(layout: SwiftUI.Text.Layout, in ctx: inout GraphicsContext) {
        var collectedSlices: [KKInlineHitMap.Slice] = []

        for line in layout {
            let runs = Array(line)

            // 1. Collect contiguous inline-code pills and mark-link segments on this line.
            var codeRects: [CGRect] = []
            var linkGroups: [(attr: KKMarkLinkAttribute, rect: CGRect)] = []

            var activeCodeRect: CGRect?
            var activeLink: (attr: KKMarkLinkAttribute, rect: CGRect)?

            for run in runs {
                let bounds = run.typographicBounds.rect

                if run[KKInlineCodeAttribute.self] != nil {
                    activeCodeRect = activeCodeRect?.union(bounds) ?? bounds
                } else if let current = activeCodeRect {
                    codeRects.append(current)
                    activeCodeRect = nil
                }

                if let linkAttr = run[KKMarkLinkAttribute.self] {
                    if let current = activeLink, current.attr.linkKey == linkAttr.linkKey {
                        activeLink = (current.attr, current.rect.union(bounds))
                    } else {
                        if let current = activeLink { linkGroups.append(current) }
                        activeLink = (linkAttr, bounds)
                    }
                } else if let current = activeLink {
                    linkGroups.append(current)
                    activeLink = nil
                }
            }
            if let current = activeCodeRect { codeRects.append(current) }
            if let current = activeLink { linkGroups.append(current) }

            // 2. Draw subtle rounded highlight behind hovered mark links.
            for group in linkGroups {
                collectedSlices.append(KKInlineHitMap.Slice(
                    linkKey: group.attr.linkKey,
                    markIDs: group.attr.markIDs,
                    rect: group.rect
                ))
                if group.attr.linkKey == hoveredLinkKey {
                    let pill = group.rect.insetBy(dx: -2.5, dy: -1)
                    let tint = group.attr.color.color.opacity(colorScheme == .dark ? 0.18 : 0.10)
                    ctx.fill(Path(roundedRect: pill, cornerRadius: 4), with: .color(tint))
                }
            }

            // 3. Draw subtle rounded highlight behind inline code spans.
            for rect in codeRects {
                let pill = rect.insetBy(dx: -2.0, dy: -0.5)
                ctx.fill(Path(roundedRect: pill, cornerRadius: 4), with: .color(inlineCodeBackground))
            }

            // 4. Draw dotted underlines beneath mark links.
            for group in linkGroups {
                let isHovered = group.attr.linkKey == hoveredLinkKey
                let y = group.rect.maxY + 0.5
                var path = Path()
                path.move(to: CGPoint(x: group.rect.minX + 0.5, y: y))
                path.addLine(to: CGPoint(x: group.rect.maxX - 0.5, y: y))
                let alpha: Double = isHovered
                    ? 0.95
                    : (group.attr.marksVisible ? (colorScheme == .dark ? 0.80 : 0.68) : (colorScheme == .dark ? 0.50 : 0.44))
                let style = StrokeStyle(
                    lineWidth: isHovered ? 1.65 : 1.45,
                    lineCap: .round,
                    dash: [0.01, 3.4]
                )
                ctx.stroke(path, with: .color(group.attr.color.color.opacity(alpha)), style: style)
            }

            // 5. Draw the text runs themselves.
            for run in runs {
                ctx.draw(run)
            }
        }

        hitMap.update(collectedSlices)
    }
}

// MARK: - AppKit Hover & Click Tracker

private struct KKInlineHoverTracker: NSViewRepresentable {
    let hitMap: KKInlineHitMap
    let messageID: UUID?
    let store: AIAnnotationStore
    let onHover: @MainActor (String, [String], CGRect) -> Void
    let onExit: @MainActor (String) -> Void
    let onClick: @MainActor ([String], String, CGRect) -> Void

    func makeNSView(context: Context) -> HoverTrackerNSView {
        let view = HoverTrackerNSView()
        view.hitMap = hitMap
        view.messageID = messageID
        view.annotationStore = store
        view.onHover = onHover
        view.onExit = onExit
        view.onClick = onClick
        return view
    }

    func updateNSView(_ nsView: HoverTrackerNSView, context: Context) {
        nsView.hitMap = hitMap
        nsView.messageID = messageID
        nsView.annotationStore = store
        nsView.onHover = onHover
        nsView.onExit = onExit
        nsView.onClick = onClick
    }
}

final class HoverTrackerNSView: NSView {
    var hitMap: KKInlineHitMap?
    var messageID: UUID?
    weak var annotationStore: AIAnnotationStore? {
        didSet {
            if oldValue !== annotationStore {
                oldValue?.unregisterLinkTargetProvider(ObjectIdentifier(self))
                if window != nil { registerProviderIfNeeded() }
            }
        }
    }
    var onHover: (@MainActor (String, [String], CGRect) -> Void)?
    var onExit: (@MainActor (String) -> Void)?
    var onClick: (@MainActor ([String], String, CGRect) -> Void)?

    private var trackingArea: NSTrackingArea?
    private var activeLinkKey: String?
    private var activeSlice: KKInlineHitMap.Slice?
    private nonisolated(unsafe) var scrollObserver: NSObjectProtocol?
    private nonisolated(unsafe) var clickMonitor: Any?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObservers()
        guard window != nil else {
            annotationStore?.unregisterLinkTargetProvider(ObjectIdentifier(self))
            clearActiveHover()
            return
        }
        registerProviderIfNeeded()
        if let clipView = enclosingScrollView?.contentView {
            clipView.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleScrollChanged() }
            }
        }
    }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
    }

    private func registerProviderIfNeeded() {
        guard let store = annotationStore else { return }
        store.registerLinkTargetProvider(ObjectIdentifier(self)) { [weak self] in
            self?.visibleLinkTargets() ?? []
        }
    }

    private func visibleLinkTargets() -> [AIAnnotationStore.LinkTarget] {
        guard let window, window.isVisible, let hitMap else { return [] }
        return hitMap.allSlices().compactMap { slice in
            guard visibleRect.intersects(slice.rect),
                  let rect = screenRect(for: slice.rect) else { return nil }
            return AIAnnotationStore.LinkTarget(
                messageID: messageID,
                linkKey: slice.linkKey,
                markIDs: slice.markIDs,
                screenRect: rect
            )
        }
    }

    private func handleScrollChanged() {
        if activeLinkKey != nil, let window {
            let localPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            updateHover(at: localPoint)
        }
        annotationStore?.notifyLinkLayoutChanged()
    }

    private func removeObservers() {
        if let scrollObserver {
            NotificationCenter.default.removeObserver(scrollObserver)
            self.scrollObserver = nil
        }
        removeClickMonitor()
    }

    private func installClickMonitor() {
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  let slice = self.activeSlice, let screenRect = self.screenRect(for: slice.rect) else {
                return event
            }
            let local = self.convert(event.locationInWindow, from: nil)
            if slice.rect.insetBy(dx: -2, dy: -3).contains(local) {
                self.onClick?(slice.markIDs, slice.linkKey, screenRect)
            }
            return event
        }
    }

    private func removeClickMonitor() {
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        updateHover(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        clearActiveHover()
    }

    private func updateHover(at localPoint: CGPoint) {
        guard let hitMap, let slice = hitMap.slice(at: localPoint),
              visibleRect.intersects(slice.rect),
              let screenRect = screenRect(for: slice.rect) else {
            clearActiveHover()
            return
        }
        if let previous = activeLinkKey, previous != slice.linkKey {
            onExit?(previous)
        }
        activeLinkKey = slice.linkKey
        activeSlice = slice
        installClickMonitor()
        onHover?(slice.linkKey, slice.markIDs, screenRect)
    }

    private func clearActiveHover() {
        removeClickMonitor()
        activeSlice = nil
        if let key = activeLinkKey {
            activeLinkKey = nil
            onExit?(key)
        }
    }

    private func screenRect(for localRect: CGRect) -> CGRect? {
        guard let window else { return nil }
        let clipped = localRect.intersection(visibleRect)
        guard !clipped.isEmpty else { return nil }
        let inWindow = convert(clipped, to: nil)
        return window.convertToScreen(inWindow)
    }
}

// MARK: - Markdown Document View

struct KKMarkdownDocumentView: View {
    let parseResult: MarkdownParseResult
    let textSize: CGFloat
    let messageID: UUID?

    @Environment(\.kkScreenAnnotations) private var screenAnnotations

    var body: some View {
        KKMarkdownObservedDocumentView(
            parseResult: parseResult,
            textSize: textSize,
            messageID: messageID,
            store: screenAnnotations ?? .empty,
            hasStore: screenAnnotations != nil
        )
    }
}

private struct KKMarkdownObservedDocumentView: View {
    let parseResult: MarkdownParseResult
    let textSize: CGFloat
    let messageID: UUID?
    @ObservedObject var store: AIAnnotationStore
    let hasStore: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.kkDiagramAccent) private var diagramAccent

    private var codePalette: KKInlineCodePalette {
        KKInlineCodePalette.resolve(accent: diagramAccent, colorScheme: colorScheme)
    }

    private var baseColor: Color {
        colorScheme == .dark ? .white : .primary
    }

    var body: some View {
        let children = Array(parseResult.document.children)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(children.enumerated()), id: \.offset) { index, child in
                KKMarkdownBlockView(
                    markup: child,
                    path: "b\(index)",
                    mathContext: parseResult.mathContext,
                    textSize: textSize,
                    baseColor: baseColor,
                    codePalette: codePalette,
                    messageID: messageID,
                    annotationStore: hasStore ? store : nil
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Block Views

private struct KKMarkdownBlockView: View {
    let markup: any Markup
    let path: String
    let mathContext: MarkdownMathContext?
    let textSize: CGFloat
    let baseColor: Color
    let codePalette: KKInlineCodePalette
    let messageID: UUID?
    let annotationStore: AIAnnotationStore?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if let paragraph = markup as? Markdown.Paragraph {
            KKParagraphView(
                paragraph: paragraph,
                path: path,
                mathContext: mathContext,
                textSize: textSize,
                baseColor: baseColor,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        } else if let heading = markup as? Markdown.Heading {
            KKHeadingView(
                heading: heading,
                path: path,
                mathContext: mathContext,
                textSize: textSize,
                baseColor: baseColor,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        } else if let codeBlock = markup as? Markdown.CodeBlock {
            KKCodeBlock(
                code: codeBlock.code.trimmingCharacters(in: .newlines),
                language: codeBlock.language
            )
        } else if let unordered = markup as? Markdown.UnorderedList {
            KKListView(
                items: Array(unordered.listItems),
                ordered: false,
                startIndex: 1,
                depth: listDepth(of: unordered),
                path: path,
                mathContext: mathContext,
                textSize: textSize,
                baseColor: baseColor,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        } else if let ordered = markup as? Markdown.OrderedList {
            KKListView(
                items: Array(ordered.listItems),
                ordered: true,
                startIndex: Int(ordered.startIndex),
                depth: listDepth(of: ordered),
                path: path,
                mathContext: mathContext,
                textSize: textSize,
                baseColor: baseColor,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        } else if let quote = markup as? Markdown.BlockQuote {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.accentColor.opacity(0.65))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(quote.children.enumerated()), id: \.offset) { idx, child in
                        KKMarkdownBlockView(
                            markup: child,
                            path: "\(path).q\(idx)",
                            mathContext: mathContext,
                            textSize: textSize,
                            baseColor: baseColor.opacity(0.85),
                            codePalette: codePalette,
                            messageID: messageID,
                            annotationStore: annotationStore
                        )
                    }
                }
            }
            .padding(.vertical, 2)
        } else if markup is Markdown.ThematicBreak {
            Divider().padding(.vertical, 4)
        } else if let table = markup as? Markdown.Table {
            KKTableView(
                table: table,
                path: path,
                mathContext: mathContext,
                textSize: textSize,
                baseColor: baseColor,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        } else if let html = markup as? Markdown.HTMLBlock {
            SwiftUI.Text(html.rawHTML.trimmingCharacters(in: .whitespacesAndNewlines))
                .font(.system(size: textSize))
                .foregroundStyle(baseColor)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            EmptyView()
        }
    }

    private func listDepth(of markup: any Markup) -> Int {
        var depth = 0
        var parent = markup.parent
        while let current = parent {
            if current is Markdown.UnorderedList || current is Markdown.OrderedList { depth += 1 }
            parent = current.parent
        }
        return depth
    }
}

private struct KKHeadingView: View {
    let heading: Markdown.Heading
    let path: String
    let mathContext: MarkdownMathContext?
    let textSize: CGFloat
    let baseColor: Color
    let codePalette: KKInlineCodePalette
    let messageID: UUID?
    let annotationStore: AIAnnotationStore?

    private var headingFontSize: CGFloat {
        let style: NSFont.TextStyle
        switch heading.level {
        case 1: style = .largeTitle
        case 2: style = .title1
        case 3: style = .title2
        case 4: style = .title3
        default: style = .headline
        }
        return NSFont.preferredFont(forTextStyle: style).pointSize * textSize / 14
    }

    private var accessibilityLevel: AccessibilityHeadingLevel {
        switch heading.level {
        case 1: .h1
        case 2: .h2
        case 3: .h3
        case 4: .h4
        case 5: .h5
        case 6: .h6
        default: .unspecified
        }
    }

    var body: some View {
        KKInlineContainerView(
            children: Array(heading.children),
            path: path,
            mathContext: mathContext,
            fontSize: headingFontSize,
            fontWeight: .semibold,
            baseColor: baseColor,
            codePalette: codePalette,
            messageID: messageID,
            annotationStore: annotationStore
        )
        .padding(.top, heading.level <= 2 ? 6 : 3)
        .padding(.bottom, 1)
        .accessibilityAddTraits(.isHeader)
        .accessibilityHeading(accessibilityLevel)
    }
}

private struct KKParagraphView: View {
    let paragraph: Markdown.Paragraph
    let path: String
    let mathContext: MarkdownMathContext?
    let textSize: CGFloat
    let baseColor: Color
    let codePalette: KKInlineCodePalette
    let messageID: UUID?
    let annotationStore: AIAnnotationStore?

    var body: some View {
        if let displayLatex = pureDisplayMathLatex {
            KKMathBlockView(latex: displayLatex, textSize: textSize)
        } else {
            KKInlineContainerView(
                children: Array(paragraph.children),
                path: path,
                mathContext: mathContext,
                fontSize: textSize,
                fontWeight: .regular,
                baseColor: baseColor,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        }
    }

    private var pureDisplayMathLatex: String? {
        guard let mathContext, !mathContext.displayMathStorage.isEmpty else { return nil }
        let children = Array(paragraph.children)
        guard children.count == 1, let text = children[0] as? Markdown.Text else { return nil }
        guard let match = KKMathPlaceholder.exactMatch(in: text.plainText), match.kind == .display else { return nil }
        return mathContext.displayMathStorage[match.id]
    }
}

private struct KKListView: View {
    let items: [Markdown.ListItem]
    let ordered: Bool
    let startIndex: Int
    let depth: Int
    let path: String
    let mathContext: MarkdownMathContext?
    let textSize: CGFloat
    let baseColor: Color
    let codePalette: KKInlineCodePalette
    let messageID: UUID?
    let annotationStore: AIAnnotationStore?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    marker(for: item, index: index)
                        .padding(.leading, depth == 0 ? 6 : 2)
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(item.children.enumerated()), id: \.offset) { childIdx, child in
                            KKMarkdownBlockView(
                                markup: child,
                                path: "\(path).i\(index).c\(childIdx)",
                                mathContext: mathContext,
                                textSize: textSize,
                                baseColor: baseColor,
                                codePalette: codePalette,
                                messageID: messageID,
                                annotationStore: annotationStore
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func marker(for item: Markdown.ListItem, index: Int) -> some View {
        if let checkbox = item.checkbox {
            Image(systemName: checkbox == .checked ? "checkmark.circle.fill" : "circle")
                .font(.system(size: textSize * 0.9))
                .foregroundStyle(checkbox == .checked ? Color.accentColor : Color.secondary)
        } else if ordered {
            SwiftUI.Text("\(startIndex + index).")
                .font(.system(size: textSize).monospacedDigit())
                .foregroundStyle(baseColor)
        } else {
            let symbol = depth == 0 ? "•" : (depth == 1 ? "◦" : "▪")
            SwiftUI.Text(symbol)
                .font(.system(size: textSize))
                .foregroundStyle(baseColor)
        }
    }
}

private struct KKTableView: View {
    let table: Markdown.Table
    let path: String
    let mathContext: MarkdownMathContext?
    let textSize: CGFloat
    let baseColor: Color
    let codePalette: KKInlineCodePalette
    let messageID: UUID?
    let annotationStore: AIAnnotationStore?

    var body: some View {
        let alignments = table.columnAlignments
        let headCells = Array(table.head.cells)
        let bodyRows = Array(table.body.rows)

        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                if !headCells.isEmpty {
                    GridRow {
                        ForEach(Array(headCells.enumerated()), id: \.offset) { col, cell in
                            cellView(
                                cell: cell,
                                path: "\(path).th\(col)",
                                isHeader: true,
                                alignment: alignment(for: col, in: alignments)
                            )
                        }
                    }
                    .background(Color.primary.opacity(0.05))
                    Divider().gridCellUnsizedAxes(.horizontal)
                }
                ForEach(Array(bodyRows.enumerated()), id: \.offset) { rowIdx, row in
                    let cells = Array(row.cells)
                    GridRow {
                        ForEach(Array(cells.enumerated()), id: \.offset) { col, cell in
                            cellView(
                                cell: cell,
                                path: "\(path).r\(rowIdx)c\(col)",
                                isHeader: false,
                                alignment: alignment(for: col, in: alignments)
                            )
                        }
                    }
                    .background(rowIdx.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.025))
                    if rowIdx < bodyRows.count - 1 {
                        Divider().gridCellUnsizedAxes(.horizontal)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .scrollIndicators(.automatic)
    }

    private func cellView(cell: Markdown.Table.Cell, path: String, isHeader: Bool, alignment: Alignment) -> some View {
        KKInlineContainerView(
            children: Array(cell.children),
            path: path,
            mathContext: mathContext,
            fontSize: textSize,
            fontWeight: isHeader ? .semibold : .regular,
            baseColor: baseColor,
            codePalette: codePalette,
            messageID: messageID,
            annotationStore: annotationStore
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: alignment)
    }

    private func alignment(for column: Int, in alignments: [Markdown.Table.ColumnAlignment?]) -> Alignment {
        guard column < alignments.count else { return .leading }
        switch alignments[column] {
        case .center: return .center
        case .right: return .trailing
        default: return .leading
        }
    }
}

// MARK: - Inline Segment Container (Text + Optional Complex Math / Image Placeholders)

private enum KKInlineSegment {
    case text(SwiftUI.Text, hasMarkLinks: Bool)
    case inlineMath(String)
    case displayMath(String)
    case externalImage
}

private struct KKInlineContainerView: View {
    let children: [any Markup]
    let path: String
    let mathContext: MarkdownMathContext?
    let fontSize: CGFloat
    let fontWeight: Font.Weight
    let baseColor: Color
    let codePalette: KKInlineCodePalette
    let messageID: UUID?
    let annotationStore: AIAnnotationStore?

    var body: some View {
        let segments = KKInlineBuilder.build(
            children: children,
            path: path,
            mathContext: mathContext,
            fontSize: fontSize,
            fontWeight: fontWeight,
            baseColor: baseColor,
            codePalette: codePalette,
            messageID: messageID,
            annotationStore: annotationStore
        )
        if segments.count == 1, case .text(let richText, let hasLinks) = segments[0] {
            KKRichInlineTextView(
                richText: richText,
                hasMarkLinks: hasLinks,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        } else if segments.allSatisfy({ if case .text = $0 { return true } else { return false } }) {
            let combined = segments.reduce(into: Optional<SwiftUI.Text>.none) { acc, seg in
                if case .text(let part, _) = seg {
                    acc = acc.map { $0 + part } ?? part
                }
            } ?? SwiftUI.Text("")
            let hasLinks = segments.contains { if case .text(_, let flag) = $0 { return flag } else { return false } }
            KKRichInlineTextView(
                richText: combined,
                hasMarkLinks: hasLinks,
                codePalette: codePalette,
                messageID: messageID,
                annotationStore: annotationStore
            )
        } else {
            KKInlineFlowLayout(verticalSpacing: 6) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let richText, let hasLinks):
                        KKRichInlineTextView(
                            richText: richText,
                            hasMarkLinks: hasLinks,
                            codePalette: codePalette,
                            messageID: messageID,
                            annotationStore: annotationStore
                        )
                    case .inlineMath(let latex):
                        KKInlineMathView(latex: latex, textSize: fontSize)
                    case .displayMath(let latex):
                        KKMathBlockView(latex: latex, textSize: fontSize)
                    case .externalImage:
                        Label("External image not loaded", systemImage: "photo.on.rectangle")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("External image omitted")
                    }
                }
            }
        }
    }
}

private struct KKRichInlineTextView: View {
    let richText: SwiftUI.Text
    let hasMarkLinks: Bool
    let codePalette: KKInlineCodePalette
    let messageID: UUID?
    let annotationStore: AIAnnotationStore?

    @Environment(\.colorScheme) private var colorScheme
    @State private var hitMap = KKInlineHitMap()
    @State private var localHoveredLinkKey: String?

    var body: some View {
        let activeHoverKey: String? = hasMarkLinks
            ? (localHoveredLinkKey ?? annotationStore?.hoveredLink?.linkKey ?? annotationStore?.reverseHighlightedLinkKey)
            : nil

        richText
            .textRenderer(KKInlineTextRenderer(
                inlineCodeBackground: codePalette.background,
                hoveredLinkKey: activeHoverKey,
                colorScheme: colorScheme,
                hitMap: hitMap
            ))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .overlay {
                if hasMarkLinks, let store = annotationStore {
                    KKInlineHoverTracker(
                        hitMap: hitMap,
                        messageID: messageID,
                        store: store,
                        onHover: { linkKey, markIDs, screenRect in
                            localHoveredLinkKey = linkKey
                            guard let resolved = store.resolveMarks(for: markIDs, in: messageID) else { return }
                            store.setLinkHover(AIAnnotationStore.LinkHover(
                                messageID: resolved.messageID,
                                linkKey: linkKey,
                                markIDs: resolved.marks.map(\.id),
                                sourceRect: screenRect
                            ))
                        },
                        onExit: { linkKey in
                            if localHoveredLinkKey == linkKey { localHoveredLinkKey = nil }
                            store.clearLinkHover(linkKey: linkKey)
                        },
                        onClick: { markIDs, linkKey, screenRect in
                            guard let resolved = store.resolveMarks(for: markIDs, in: messageID) else { return }
                            if store.visibleMessageID != resolved.messageID {
                                store.show(resolved.messageID)
                            } else if store.occluded {
                                store.peek()
                            }
                            store.setLinkHover(AIAnnotationStore.LinkHover(
                                messageID: resolved.messageID,
                                linkKey: linkKey,
                                markIDs: resolved.marks.map(\.id),
                                sourceRect: screenRect
                            ))
                        }
                    )
                }
            }
    }
}

// MARK: - Inline Text Builder

@MainActor
private enum KKInlineBuilder {
    struct StyleState {
        var fontSize: CGFloat
        var baseWeight: Font.Weight
        var isBold = false
        var isItalic = false
        var isStrikethrough = false
        var baseColor: Color
        var codePalette: KKInlineCodePalette
        var linkURL: URL?
        var markLink: KKMarkLinkAttribute?

        func bodyFont() -> Font {
            let weight: Font.Weight = isBold ? .bold : baseWeight
            let base = Font.system(size: fontSize, weight: weight)
            return isItalic ? base.italic() : base
        }

        func codeFont() -> Font {
            let weight: Font.Weight = isBold ? .semibold : (baseWeight == .semibold ? .semibold : .regular)
            let base = Font.system(size: max(10, fontSize * 0.92), weight: weight, design: .monospaced)
            return isItalic ? base.italic() : base
        }
    }

    static func build(
        children: [any Markup],
        path: String,
        mathContext: MarkdownMathContext?,
        fontSize: CGFloat,
        fontWeight: Font.Weight,
        baseColor: Color,
        codePalette: KKInlineCodePalette,
        messageID: UUID?,
        annotationStore: AIAnnotationStore?
    ) -> [KKInlineSegment] {
        var segments: [KKInlineSegment] = []
        var buffer: SwiftUI.Text?
        var bufferHasLinks = false
        var linkCounter = 0

        let initialState = StyleState(
            fontSize: fontSize,
            baseWeight: fontWeight,
            baseColor: baseColor,
            codePalette: codePalette
        )

        func appendText(_ piece: SwiftUI.Text) {
            buffer = buffer.map { $0 + piece } ?? piece
        }

        func flushBuffer() {
            guard let text = buffer else { return }
            segments.append(.text(text, hasMarkLinks: bufferHasLinks))
            buffer = nil
            bufferHasLinks = false
        }

        func appendPlainText(_ string: String, state: StyleState) {
            guard !string.isEmpty else { return }
            var attr = AttributedString(string)
            attr.font = state.bodyFont()
            if let url = state.linkURL {
                attr.link = url
                attr.foregroundColor = Color.accentColor
                attr.underlineStyle = .single
            } else {
                attr.foregroundColor = state.baseColor
            }
            if state.isStrikethrough { attr.strikethroughStyle = .single }
            var piece = SwiftUI.Text(attr)
            if let markLink = state.markLink {
                piece = piece.customAttribute(markLink)
                bufferHasLinks = true
            }
            appendText(piece)
        }

        func visit(_ node: any Markup, state: StyleState) {
            if let text = node as? Markdown.Text {
                let raw = text.plainText
                let placeholders = KKMathPlaceholder.segments(in: raw, mathContext: mathContext)
                if placeholders.isEmpty {
                    appendPlainText(raw, state: state)
                } else {
                    var cursor = raw.startIndex
                    for placeholder in placeholders {
                        if cursor < placeholder.range.lowerBound {
                            appendPlainText(String(raw[cursor..<placeholder.range.lowerBound]), state: state)
                        }
                        flushBuffer()
                        switch placeholder.kind {
                        case .inline:
                            segments.append(.inlineMath(placeholder.latex))
                        case .display:
                            segments.append(.displayMath(placeholder.latex))
                        }
                        cursor = placeholder.range.upperBound
                    }
                    if cursor < raw.endIndex {
                        appendPlainText(String(raw[cursor...]), state: state)
                    }
                }
            } else if node is Markdown.SoftBreak {
                appendPlainText(" ", state: state)
            } else if node is Markdown.LineBreak {
                appendPlainText("\n", state: state)
            } else if let inlineCode = node as? Markdown.InlineCode {
                var attr = AttributedString(inlineCode.code)
                attr.font = state.codeFont()
                attr.foregroundColor = state.linkURL != nil ? Color.accentColor : state.codePalette.foreground
                if let url = state.linkURL {
                    attr.link = url
                    attr.underlineStyle = .single
                }
                if state.isStrikethrough { attr.strikethroughStyle = .single }
                var piece = SwiftUI.Text(attr).customAttribute(KKInlineCodeAttribute())
                if let markLink = state.markLink {
                    piece = piece.customAttribute(markLink)
                    bufferHasLinks = true
                }
                appendText(piece)
            } else if let strong = node as? Markdown.Strong {
                var next = state
                next.isBold = true
                for child in strong.children { visit(child, state: next) }
            } else if let emphasis = node as? Markdown.Emphasis {
                var next = state
                next.isItalic = true
                for child in emphasis.children { visit(child, state: next) }
            } else if let strike = node as? Markdown.Strikethrough {
                var next = state
                next.isStrikethrough = true
                for child in strike.children { visit(child, state: next) }
            } else if let link = node as? Markdown.Link {
                if let dest = link.destination, let requestedIDs = AIAnnotationLink.markIDs(from: dest) {
                    var next = state
                    if let resolved = annotationStore?.resolveMarks(for: requestedIDs, in: messageID),
                       let primary = resolved.marks.first {
                        let key = "\(path).mark\(linkCounter)"
                        linkCounter += 1
                        let visible = annotationStore?.visibleMessageID == resolved.messageID
                        next.markLink = KKMarkLinkAttribute(
                            linkKey: key,
                            markIDs: resolved.marks.map(\.id),
                            color: primary.paint,
                            marksVisible: visible
                        )
                    }
                    for child in link.children { visit(child, state: next) }
                } else if let dest = link.destination, let url = URL(string: dest), url.scheme != nil {
                    var next = state
                    next.linkURL = url
                    for child in link.children { visit(child, state: next) }
                } else {
                    for child in link.children { visit(child, state: state) }
                }
            } else if let image = node as? Markdown.Image {
                if let source = image.source, let url = URL(string: source),
                   let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                    flushBuffer()
                    segments.append(.externalImage)
                } else {
                    appendPlainText(image.plainText, state: state)
                }
            } else if let html = node as? Markdown.InlineHTML {
                appendPlainText(html.rawHTML, state: state)
            } else {
                for child in node.children { visit(child, state: state) }
            }
        }

        for child in children {
            visit(child, state: initialState)
        }
        flushBuffer()
        return segments
    }
}

// MARK: - Math Placeholders & SwiftMath Views

private enum KKMathPlaceholder {
    enum Kind { case inline, display }
    struct Segment {
        let kind: Kind
        let id: UUID
        let range: Range<String.Index>
        let latex: String
    }

    private static let prefix = "markdownview-math("
    private static let suffix = ")"

    static func exactMatch(in text: String) -> (kind: Kind, id: UUID)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(prefix), trimmed.hasSuffix(suffix) else { return nil }
        let start = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
        let end = trimmed.index(trimmed.endIndex, offsetBy: -suffix.count)
        let payload = trimmed[start..<end]
        let parts = payload.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        case "inline": return (.inline, id)
        case "display": return (.display, id)
        default: return nil
        }
    }

    static func segments(in text: String, mathContext: MarkdownMathContext?) -> [Segment] {
        guard let mathContext,
              !mathContext.inlineMathStorage.isEmpty || !mathContext.displayMathStorage.isEmpty,
              text.contains(prefix) else { return [] }
        var result: [Segment] = []
        var search = text.startIndex..<text.endIndex
        while let prefixRange = text.range(of: prefix, range: search) {
            let afterPrefix = prefixRange.upperBound..<text.endIndex
            guard let suffixRange = text.range(of: suffix, range: afterPrefix) else { break }
            let fullRange = prefixRange.lowerBound..<suffixRange.upperBound
            if let match = exactMatch(in: String(text[fullRange])) {
                let latex: String? = match.kind == .inline
                    ? mathContext.inlineMathStorage[match.id]
                    : mathContext.displayMathStorage[match.id]
                if let latex {
                    result.append(Segment(kind: match.kind, id: match.id, range: fullRange, latex: latex))
                    search = fullRange.upperBound..<text.endIndex
                    continue
                }
            }
            search = prefixRange.upperBound..<text.endIndex
        }
        return result
    }

    @MainActor
    static func stripDelimiters(_ latex: String) -> String {
        MathMarkdown.strippingDelimiters(latex)
    }
}

private struct KKMathBlockView: View {
    let latex: String
    let textSize: CGFloat

    var body: some View {
        ScrollView(.horizontal) {
            KKSwiftMathLabelView(
                equation: KKMathPlaceholder.stripDelimiters(latex),
                fontSize: textSize + 2,
                labelMode: .display,
                textAlignment: .center
            )
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.automatic)
        .frame(maxWidth: .infinity)
    }
}

private struct KKInlineMathView: View {
    let latex: String
    let textSize: CGFloat

    var body: some View {
        ViewThatFits(in: .horizontal) {
            KKSwiftMathLabelView(
                equation: KKMathPlaceholder.stripDelimiters(latex),
                fontSize: textSize,
                labelMode: .text,
                textAlignment: .left
            )
            ScrollView(.horizontal) {
                KKSwiftMathLabelView(
                    equation: KKMathPlaceholder.stripDelimiters(latex),
                    fontSize: textSize,
                    labelMode: .text,
                    textAlignment: .left
                )
            }
        }
    }
}

private struct KKSwiftMathLabelView: NSViewRepresentable {
    let equation: String
    let fontSize: CGFloat
    let labelMode: MTMathUILabelMode
    let textAlignment: MTTextAlignment

    @Environment(\.colorScheme) private var colorScheme

    func makeNSView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    func updateNSView(_ label: MTMathUILabel, context: Context) {
        LaTeXCompatibility.registerSymbols()
        label.latex = equation
        label.fontSize = fontSize
        label.labelMode = labelMode
        label.textAlignment = textAlignment
        label.textColor = MTColor(colorScheme == .dark ? Color.white : Color.black)
        label.displayErrorInline = false
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView label: MTMathUILabel, context: Context) -> CGSize? {
        label.fittingSize
    }
}

// MARK: - Inline Flow Layout (used only when complex inline math mixes with text)

private struct KKInlineFlowLayout: Layout {
    var verticalSpacing: CGFloat = 6

    struct Placement {
        var origin: CGPoint
        var size: CGSize
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [Placement]) -> CGSize {
        guard !subviews.isEmpty, let containerWidth = proposal.width, containerWidth > 0 else { return .zero }
        let subProposal = ProposedViewSize(width: containerWidth, height: nil)
        cache = Array(repeating: Placement(origin: .zero, size: .zero), count: subviews.count)

        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var rowStart = 0
        var maxWidth: CGFloat = 0

        func finishRow(end: Int) {
            for idx in rowStart..<end {
                cache[idx].origin.y = y + (rowHeight - cache[idx].size.height) / 2
            }
        }

        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(subProposal)
            if x > 0 && x + size.width > containerWidth {
                finishRow(end: index)
                y += rowHeight + verticalSpacing
                x = 0
                rowHeight = 0
                rowStart = index
            }
            cache[index] = Placement(origin: CGPoint(x: x, y: y), size: size)
            x += size.width
            maxWidth = max(maxWidth, min(x, containerWidth))
            rowHeight = max(rowHeight, size.height)
        }
        finishRow(end: subviews.count)
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [Placement]) {
        for (index, subview) in subviews.enumerated() where index < cache.count {
            let item = cache[index]
            subview.place(
                at: CGPoint(x: bounds.minX + item.origin.x, y: bounds.minY + item.origin.y),
                anchor: .topLeading,
                proposal: ProposedViewSize(item.size)
            )
        }
    }

    func makeCache(subviews: Subviews) -> [Placement] { [] }
}
