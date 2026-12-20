import AppKit

/// Displays a dotted, click-through, non-key outline at the original quiet-space rectangle when
/// a local decision model moves kk somewhere else. Excluded from screen captures via both
/// `sharingType = .none` and kk's own-process exclusion in `ScreenCaptureService`.
@MainActor
final class OriginalPlacementOutlineController {
    private(set) var panel: NSPanel?
    private(set) var displayedRect: CGRect?
    var isVisible: Bool { panel?.isVisible == true }

    func show(originalRect: CGRect, chosenRect: CGRect, on screen: NSScreen, popup: NSWindow) {
        guard !PlacementCandidateGenerator.rectsCoincide(originalRect, chosenRect, tolerance: 1.0) else {
            hide()
            return
        }
        let clipped = originalRect.intersection(screen.frame)
        guard !clipped.isNull, clipped.width > 4, clipped.height > 4 else {
            hide()
            return
        }
        let panel = panel ?? makePanel()
        guard let view = panel.contentView as? OriginalOutlineView else { return }
        view.outlineColor = popup.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .systemTeal
            : .systemBlue
        // Draw slightly inset inside the panel frame so strokes never clip on Retina or non-Retina displays.
        let frame = clipped.integral
        panel.setFrame(frame, display: false)
        // Sit directly beneath the popup without dropping behind normal app windows.
        panel.level = popup.level
        panel.sharingType = .none
        view.needsDisplay = true
        displayedRect = frame
        panel.order(.below, relativeTo: popup.windowNumber)
    }

    func hide() {
        displayedRect = nil
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.contentView = OriginalOutlineView()
        self.panel = panel
        return panel
    }
}

private final class OriginalOutlineView: NSView {
    var outlineColor: NSColor = .systemBlue

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current?.compositingOperation = .copy
        NSColor.clear.setFill()
        NSBezierPath(rect: dirtyRect).fill()
        NSGraphicsContext.restoreGraphicsState()

        let inset = bounds.insetBy(dx: 1.5, dy: 1.5)
        guard inset.width > 4, inset.height > 4 else { return }
        let path = NSBezierPath(roundedRect: inset, xRadius: 16, yRadius: 16)
        path.lineWidth = 1.75
        path.setLineDash([4, 4], count: 2, phase: 0)
        outlineColor.withAlphaComponent(0.75).setStroke()
        path.stroke()
    }
}
