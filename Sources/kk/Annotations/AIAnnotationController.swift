import AppKit
import Combine

/// Shows the model's marks over the live screen: one click-through overlay per display, just
/// below kk's window, so the user can click exactly what a mark points at. kk moves aside when
/// it would cover a mark, and the marks are removed when the display layout changes.
@MainActor
final class AIAnnotationController {
    let store: AIAnnotationStore
    private weak var panelController: PanelController?
    private let placementCapture: @Sendable (CGDirectDisplayID?) async throws -> CGImage
    private var overlays: [(panel: NSPanel, view: AIAnnotationOverlayView)] = []
    private var connectorOverlays: [(screen: NSScreen, panel: NSPanel, view: AIAnnotationConnectorOverlayView)] = []
    private var displayedMarks: [(mark: AIAnnotation, displayFrame: CGRect)] = []
    private(set) var activeConnectorArrows: [AIAnnotationConnectorArrow] = []
    private var footprints: [CGRect] = []
    private var suspended = false
    private var subscriptions: Set<AnyCancellable> = []
    private var styleSubscription: Set<AnyCancellable> = []
    private var flagsMonitor: Any?
    private var peekTask: Task<Void, Never>?
    private var stalenessTask: Task<Void, Never>?
    private var occlusionTask: Task<Void, Never>?
    private(set) var shownMessageID: UUID?

    var isVisible: Bool { !overlays.isEmpty }
    var overlayPanels: [NSPanel] { overlays.map(\.panel) }
    var connectorPanels: [NSPanel] { connectorOverlays.map(\.panel) }

    init(store: AIAnnotationStore, panelController: PanelController?,
         placementCapture: @escaping @Sendable (CGDirectDisplayID?) async throws -> CGImage = { _ in throw CancellationError() }) {
        self.store = store
        self.panelController = panelController
        self.placementCapture = placementCapture
        store.onShow = { [weak self] id in self?.show(id) }
        store.onHide = { [weak self] in self?.removeOverlays() }
        store.onPeek = { [weak self] in self?.peek(for: .seconds(2.5)) }
        store.onHighlight = { [weak self] ids in self?.overlays.forEach { $0.view.highlighted = ids } }
        store.onLinkHover = { [weak self] hover in self?.updateConnector(for: hover) }
        store.$markStyle.dropFirst().removeDuplicates().receive(on: RunLoop.main).sink { [weak self] _ in
            // Redraw with the new color, text size, or line weight.
            guard let self, let id = self.shownMessageID else { return }
            self.show(id)
        }.store(in: &styleSubscription)
    }

    /// The screen showing `display` now, if it still has the geometry it had at capture.
    static func screen(matching display: CapturedDisplay, in screens: [NSScreen] = NSScreen.screens) -> NSScreen? {
        let candidates = display.displayID.map { id in screens.filter { DisplayResolver.displayID(for: $0) == id } } ?? screens
        return candidates.first { abs($0.frame.minX - display.frame.minX) < 1 && abs($0.frame.minY - display.frame.minY) < 1
            && abs($0.frame.width - display.frame.width) < 1 && abs($0.frame.height - display.frame.height) < 1 }
    }

    func show(_ messageID: UUID) {
        guard let entry = store.entries[messageID] else { return }
        removeOverlays()
        store.notice = nil
        var missing = false
        let colored = store.displayMarks(entry)
        let style = AIAnnotationRenderer.Style(markStyle: store.markStyle)
        for (index, display) in entry.displays.enumerated() {
            let marks = colored.filter { $0.display == index }
            guard !marks.isEmpty else { continue }
            guard let screen = Self.screen(matching: display) else { missing = true; continue }
            overlays.append(makeOverlay(marks, on: screen))
            displayedMarks += marks.map { ($0, screen.frame) }
            footprints += AIAnnotationRenderer.footprints(marks, size: screen.frame.size, style: style).map { AIAnnotationGeometry.screenRect($0, display: screen.frame) }
        }
        let orphaned = entry.marks.contains { $0.display >= entry.displays.count }
        guard !overlays.isEmpty else {
            store.markHidden()
            store.notice = entry.displays.isEmpty
                ? "These marks can't be placed on your screen. Use Preview to see them on the capture."
                : "Your display arrangement changed since the capture. Use Preview to see the marks."
            return
        }
        shownMessageID = messageID
        panelController?.screenMarksActive = true
        orderOverlays()
        // Move kk aside when it would cover a mark. The user can still drag it back.
        let clear = panelController?.dodge(avoiding: footprints) ?? true
        store.occluded = !clear
        store.markVisible(messageID)
        if missing || orphaned { store.notice = "Some marks belong to a display that changed since the capture. Use Preview to see them." }
        observe()
        checkStaleness(entry)
    }

    private func makeOverlay(_ marks: [AIAnnotation], on screen: NSScreen) -> (panel: NSPanel, view: AIAnnotationOverlayView) {
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        // Without canJoinAllSpaces the marks stay on the Space whose windows they point at.
        panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .stationary]
        panel.setAccessibilityElement(false)
        let view = AIAnnotationOverlayView(marks: marks, markStyle: store.markStyle)
        view.frame = CGRect(origin: .zero, size: screen.frame.size)
        view.autoresizingMask = [.width, .height]
        view.highlighted = store.highlightedIDs
        panel.contentView = view
        panel.setFrame(screen.frame, display: false)
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.alphaValue = animate ? 0 : 1
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                panel.animator().alphaValue = 1
            }
        }
        return (panel, view)
    }

    /// Overlays sit just below kk's window, so a mark never covers the chat. While the user's
    /// drawing canvas is up, they go above it (still below kk and the drawing toolbar's level)
    /// so a frozen screen doesn't hide them; they never become part of the user's drawing.
    func orderOverlays() {
        guard !suspended else { return }
        let drawing = panelController?.annotationLayerActive == true
        for overlay in overlays {
            overlay.panel.level = drawing ? NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1) : .floating
            if let panel = panelController?.panel, panel.isVisible {
                overlay.panel.order(.below, relativeTo: panel.windowNumber)
            } else {
                overlay.panel.orderFrontRegardless()
            }
        }
    }

    private func observe() {
        subscriptions.removeAll()
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isVisible else { return }
                // Moved or resized displays would put the marks in the wrong places.
                self.removeOverlays()
                self.store.notice = "Your display settings changed, so the marks were removed. Use Preview to see them on the capture."
            }.store(in: &subscriptions)
        if let panel = panelController?.panel {
            NotificationCenter.default.publisher(for: NSWindow.didMoveNotification, object: panel)
                .merge(with: NotificationCenter.default.publisher(for: NSWindow.didResizeNotification, object: panel))
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in
                    self?.store.clearLinkHover()
                    self?.scheduleOcclusionCheck()
                }
                .store(in: &subscriptions)
        }
        if flagsMonitor == nil {
            // Holding Option fades kk so marks under it can be seen.
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
                guard let self, self.isVisible else { return event }
                let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
                self.peekTask?.cancel()
                self.panelController?.setPeeking(flags == .option)
                return event
            }
        }
    }

    private func scheduleOcclusionCheck() {
        occlusionTask?.cancel()
        occlusionTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, self.isVisible, let frame = self.panelController?.panel?.frame else { return }
            let occluded = self.footprints.contains { $0.intersects(frame) }
            if self.store.occluded != occluded { self.store.occluded = occluded }
        }
    }

    /// Compares the capture with the screen now, around each mark. If the user scrolled or
    /// switched windows while the answer streamed, the marks may point at the wrong things.
    private func checkStaleness(_ entry: AIAnnotationStore.Entry) {
        stalenessTask?.cancel()
        let capture = placementCapture
        stalenessTask = Task { [weak self] in
            for (index, display) in entry.displays.enumerated() where index < entry.images.count {
                let regions = entry.marks.filter { $0.display == index }.map { $0.bounds.insetBy(dx: -30, dy: -30) }
                guard !regions.isEmpty, let original = ImageProcessor.cgImage(from: entry.images[index]),
                      let current = try? await capture(display.displayID) else { continue }
                let changed = await Task.detached(priority: .utility) { AIAnnotationStaleness.changed(original: original, current: current, regions: regions) }.value
                guard let self, !Task.isCancelled, self.shownMessageID == entry.messageID else { return }
                if changed {
                    self.store.notice = "Your screen changed since the capture, so some marks may be off. Preview shows them on the capture."
                    return
                }
            }
        }
    }

    func peek(for duration: Duration) {
        guard isVisible else { return }
        peekTask?.cancel()
        panelController?.setPeeking(true)
        peekTask = Task { [weak self] in
            try? await Task.sleep(for: duration)
            guard !Task.isCancelled else { return }
            self?.panelController?.setPeeking(false)
        }
    }

    func hide() {
        store.hide()
    }

    func suspend() {
        suspended = true
        overlays.forEach { $0.panel.orderOut(nil) }
        removeConnectorOverlays()
    }

    func resume() {
        suspended = false
        orderOverlays()
        if let hover = store.hoveredLink {
            updateConnector(for: hover)
        }
    }

    private func updateConnector(for hover: AIAnnotationStore.LinkHover?) {
        guard !suspended, let hover, isVisible, hover.messageID == shownMessageID else {
            removeConnectorOverlays()
            return
        }
        let requested = Set(hover.markIDs)
        let targets = displayedMarks.filter { requested.contains($0.mark.id) }
        let arrows = targets.compactMap { target in
            AIAnnotationConnectorGeometry.arrow(
                from: hover.sourceRect,
                to: target.mark,
                displayFrame: target.displayFrame,
                markStyle: store.markStyle
            )
        }
        guard !arrows.isEmpty else {
            removeConnectorOverlays()
            return
        }
        activeConnectorArrows = arrows
        let unionBounds = arrows.reduce(into: CGRect.null) { $0 = $0.union($1.boundingRect) }
        let screens = NSScreen.screens.filter { $0.frame.intersects(unionBounds) }
        guard !screens.isEmpty else {
            removeConnectorOverlays()
            return
        }

        let connectorLevel = NSWindow.Level(rawValue: max(
            panelController?.panel?.level.rawValue ?? NSWindow.Level.floating.rawValue,
            NSWindow.Level.floating.rawValue
        ) + 2)
        let lineWidth = store.markStyle.lineWidth

        // Reuse existing connector panels for matching screens to keep hover redraws instant.
        var nextOverlays: [(screen: NSScreen, panel: NSPanel, view: AIAnnotationConnectorOverlayView)] = []
        for screen in screens {
            if let existing = connectorOverlays.first(where: { $0.screen == screen }) {
                existing.panel.level = connectorLevel
                existing.panel.setFrame(screen.frame, display: false)
                existing.view.screenOrigin = screen.frame.origin
                existing.view.lineWidth = lineWidth
                existing.view.arrows = arrows
                existing.panel.orderFrontRegardless()
                nextOverlays.append(existing)
            } else {
                let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
                panel.isOpaque = false
                panel.backgroundColor = .clear
                panel.hasShadow = false
                panel.ignoresMouseEvents = true
                panel.hidesOnDeactivate = false
                panel.isReleasedWhenClosed = false
                panel.level = connectorLevel
                panel.collectionBehavior = [.fullScreenAuxiliary, .ignoresCycle, .stationary]
                panel.setAccessibilityElement(false)
                let view = AIAnnotationConnectorOverlayView(frame: CGRect(origin: .zero, size: screen.frame.size))
                view.autoresizingMask = [.width, .height]
                view.screenOrigin = screen.frame.origin
                view.lineWidth = lineWidth
                view.arrows = arrows
                panel.contentView = view
                panel.setFrame(screen.frame, display: false)
                let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                panel.alphaValue = animate ? 0 : 1
                panel.orderFrontRegardless()
                if animate {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.12
                        panel.animator().alphaValue = 1
                    }
                }
                nextOverlays.append((screen, panel, view))
            }
        }
        let keptScreens = Set(nextOverlays.map { ObjectIdentifier($0.screen) })
        for old in connectorOverlays where !keptScreens.contains(ObjectIdentifier(old.screen)) {
            old.panel.orderOut(nil)
            old.panel.close()
        }
        connectorOverlays = nextOverlays
    }

    private func removeConnectorOverlays() {
        for overlay in connectorOverlays {
            overlay.panel.orderOut(nil)
            overlay.panel.close()
        }
        connectorOverlays = []
        activeConnectorArrows = []
    }

    private func removeOverlays() {
        removeConnectorOverlays()
        for overlay in overlays { overlay.panel.orderOut(nil); overlay.panel.close() }
        let wasVisible = !overlays.isEmpty
        overlays = []
        displayedMarks = []
        footprints = []
        shownMessageID = nil
        subscriptions.removeAll()
        stalenessTask?.cancel()
        occlusionTask?.cancel()
        peekTask?.cancel()
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor); self.flagsMonitor = nil }
        if wasVisible {
            panelController?.setPeeking(false)
            panelController?.screenMarksActive = false
            panelController?.endDodge()
        }
        store.markHidden()
    }
}

final class AIAnnotationOverlayView: NSView {
    let marks: [AIAnnotation]
    let markStyle: ScreenMarkStyle
    var highlighted: Set<String> = [] { didSet { if oldValue != highlighted { needsDisplay = true } } }

    init(marks: [AIAnnotation], markStyle: ScreenMarkStyle = ScreenMarkStyle()) {
        self.marks = marks
        self.markStyle = markStyle
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        AIAnnotationRenderer.draw(marks, in: context, size: bounds.size, style: .init(scale: 1, highlighted: highlighted, markStyle: markStyle))
    }
}

/// Detects a screen that changed under the marks since it was captured.
enum AIAnnotationStaleness {
    static let sampleWidth = 240

    static func changed(original: CGImage, current: CGImage, regions: [CGRect]) -> Bool {
        let height = max(1, Int((CGFloat(sampleWidth) * CGFloat(original.height) / CGFloat(max(1, original.width))).rounded()))
        guard let a = grayscale(original, width: sampleWidth, height: height),
              let b = grayscale(current, width: sampleWidth, height: height) else { return false }
        for region in regions {
            let x0 = max(0, Int(region.minX / 1000 * CGFloat(sampleWidth))), x1 = min(sampleWidth, Int(ceil(region.maxX / 1000 * CGFloat(sampleWidth))))
            let y0 = max(0, Int(region.minY / 1000 * CGFloat(height))), y1 = min(height, Int(ceil(region.maxY / 1000 * CGFloat(height))))
            guard x1 > x0, y1 > y0 else { continue }
            var different = 0
            for y in y0..<y1 {
                for x in x0..<x1 where abs(Int(a[y * sampleWidth + x]) - Int(b[y * sampleWidth + x])) > 40 { different += 1 }
            }
            if Double(different) / Double((x1 - x0) * (y1 - y0)) > 0.2 { return true }
        }
        return false
    }

    /// Top-down rows of 8-bit gray.
    private static func grayscale(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }
}
