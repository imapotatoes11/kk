import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import kk

final class InlineCodeAndAnnotationLinkTests: XCTestCase {
    func testParsesSingleAndMultiMarkLinks() {
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "kk-mark:1"), ["1"])
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "kk-mark:shared"), ["shared"])
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "kk-mark://deepest"), ["deepest"])
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "kk-mark:#2"), ["2"])
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "kk-mark:1,2"), ["1", "2"])
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "kk-mark:1, 2; 1 + three"), ["1", "2", "three"])
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "KK-MARK:a%20b,c"), ["a", "b", "c"])
        XCTAssertEqual(AIAnnotationLink.markIDs(from: "kk-annotate:save"), ["save"])
        XCTAssertNil(AIAnnotationLink.markIDs(from: "kk-mark:"))
        XCTAssertNil(AIAnnotationLink.markIDs(from: "https://example.com"))
        XCTAssertNil(AIAnnotationLink.markIDs(from: "#section"))
    }

    func testStrippingUnwrapsMarkLinksAndPreservesCode() {
        let answer = """
        Look at [the mutated list](kk-mark:1) and [`arr[0]`](kk-mark:1,2), plus [regular link](https://example.com).
        Literal `[not stripped](kk-mark:1)` inside inline code stays intact.

        ```markdown
        [fenced](kk-mark:1)
        ```

        ```kk-annotate
        {"annotations": [{"id": "1", "kind": "box", "rect": [10, 10, 50, 50]}]}
        ```
        """
        let stripped = AIAnnotationParser.stripping(answer)
        XCTAssertTrue(stripped.contains("Look at the mutated list and `arr[0]`, plus [regular link](https://example.com)."))
        XCTAssertTrue(stripped.contains("Literal `[not stripped](kk-mark:1)` inside inline code stays intact."))
        XCTAssertTrue(stripped.contains("[fenced](kk-mark:1)"))
        XCTAssertFalse(stripped.contains("kk-annotate"))
    }

    func testInlineCodePaletteIsLighterAndLessSaturatedThanRawAccent() throws {
        let rawPurple = try XCTUnwrap(NSColor.systemPurple.usingColorSpace(.sRGB))
        var rawH: CGFloat = 0, rawS: CGFloat = 0, rawB: CGFloat = 0, rawA: CGFloat = 0
        rawPurple.getHue(&rawH, saturation: &rawS, brightness: &rawB, alpha: &rawA)

        let light = KKInlineCodePalette.resolve(accent: .systemPurple, colorScheme: .light)
        let lightBG = try XCTUnwrap(NSColor(light.background).usingColorSpace(.sRGB))
        var bgH: CGFloat = 0, bgS: CGFloat = 0, bgB: CGFloat = 0, bgA: CGFloat = 0
        lightBG.getHue(&bgH, saturation: &bgS, brightness: &bgB, alpha: &bgA)
        XCTAssertLessThan(bgA, 0.095, "Background highlight should be lighter than the old 0.10 opacity")
        XCTAssertGreaterThan(bgA, 0.04, "Background highlight should still be visible")
        XCTAssertLessThan(bgS, rawS, "Background highlight should be less saturated than raw accent")

        let lightFG = try XCTUnwrap(NSColor(light.foreground).usingColorSpace(.sRGB))
        var fgH: CGFloat = 0, fgS: CGFloat = 0, fgB: CGFloat = 0, fgA: CGFloat = 0
        lightFG.getHue(&fgH, saturation: &fgS, brightness: &fgB, alpha: &fgA)
        XCTAssertLessThan(fgS, rawS, "Foreground text should be less saturated than raw accent")

        let dark = KKInlineCodePalette.resolve(accent: .systemPurple, colorScheme: .dark)
        let darkFG = try XCTUnwrap(NSColor(dark.foreground).usingColorSpace(.sRGB))
        XCTAssertGreaterThan(darkFG.brightnessComponent, 0.8, "Dark mode inline code text stays bright and readable")

        // Graphite / neutral accent stays neutral.
        let neutral = KKInlineCodePalette.resolve(accent: .systemGray, colorScheme: .light)
        let neutralBG = try XCTUnwrap(NSColor(neutral.background).usingColorSpace(.sRGB))
        XCTAssertLessThan(neutralBG.saturationComponent, 0.1)
    }

    func testConnectorGeometryEndpointsAndCurves() throws {
        let display = CGRect(x: 0, y: 0, width: 1500, height: 900)
        // Text snippet on the left (kk panel), box mark on the right.
        let source = CGRect(x: 200, y: 500, width: 140, height: 18)
        let rightMark = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 600, y: 300, width: 120, height: 100)), color: .red)
        let rightArrow = try XCTUnwrap(AIAnnotationConnectorGeometry.arrow(from: source, to: rightMark, displayFrame: display))
        XCTAssertGreaterThan(rightArrow.start.x, source.maxX, "Arrow leaves from the right edge toward a right-side mark")
        XCTAssertEqual(rightArrow.start.y, source.midY, accuracy: 0.5)
        let boxScreen = AIAnnotationGeometry.screenRect(AIAnnotationGeometry.rect(CGRect(x: 600, y: 300, width: 120, height: 100), in: display.size), display: display)
        XCTAssertFalse(boxScreen.contains(rightArrow.end), "Arrowhead stops cleanly outside the box border")
        XCTAssertLessThan(rightArrow.end.x, boxScreen.minX, "Arrowhead approaches the left edge of the right-side box")

        // Mark to the left of the text snippet.
        let leftSource = CGRect(x: 1100, y: 500, width: 120, height: 18)
        let leftMark = AIAnnotation(id: "2", display: 0, shape: .ellipse(CGRect(x: 100, y: 400, width: 100, height: 80)), color: .blue)
        let leftArrow = try XCTUnwrap(AIAnnotationConnectorGeometry.arrow(from: leftSource, to: leftMark, displayFrame: display))
        XCTAssertLessThan(leftArrow.start.x, leftSource.minX, "Arrow leaves from the left edge toward a left-side mark")

        // Point mark directly below the text snippet.
        let belowMark = AIAnnotation(id: "3", display: 0, shape: .point(CGPoint(x: 180, y: 800)), color: .green)
        let belowArrow = try XCTUnwrap(AIAnnotationConnectorGeometry.arrow(from: source, to: belowMark, displayFrame: display))
        XCTAssertLessThan(belowArrow.start.y, source.minY, "Arrow leaves from bottom edge toward a mark directly below")
        XCTAssertEqual(belowArrow.color, AIAnnotationColoring.RGB(.green))
    }

    @MainActor
    func testStoreResolvesMarksAndGuardsHoverClearByKey() {
        let store = AIAnnotationStore()
        let msgID = UUID()
        let m1 = AIAnnotation(id: "shared", display: 0, shape: .box(CGRect(x: 600, y: 400, width: 120, height: 80)), color: .red, label: "shared mutated twice", step: 1)
        let m2 = AIAnnotation(id: "deepest", display: 0, shape: .box(CGRect(x: 500, y: 750, width: 120, height: 90)), color: .blue, label: "deepest frame", step: 2)
        store.register(.init(messageID: msgID, marks: [m1, m2], displays: [], images: [], phase: .ready(.verified), codes: []))
        store.markVisible(msgID)

        let resolved = store.resolveMarks(for: ["SHARED", "2", "shared", "missing"], in: msgID)
        XCTAssertEqual(resolved?.marks.map(\.id), ["shared", "deepest"])

        let hoverA = AIAnnotationStore.LinkHover(messageID: msgID, linkKey: "a", markIDs: ["shared", "deepest"], sourceRect: CGRect(x: 100, y: 400, width: 80, height: 16))
        let hoverB = AIAnnotationStore.LinkHover(messageID: msgID, linkKey: "b", markIDs: ["deepest"], sourceRect: CGRect(x: 100, y: 360, width: 80, height: 16))
        store.setLinkHover(hoverA)
        XCTAssertEqual(store.highlightedIDs, ["shared", "deepest"])
        store.setLinkHover(hoverB)
        store.clearLinkHover(linkKey: "a")
        XCTAssertEqual(store.hoveredLink, hoverB, "Stale exit from link A must not clear active hover on link B")
        XCTAssertEqual(store.highlightedIDs, ["deepest"])
        store.clearLinkHover(linkKey: "b")
        XCTAssertNil(store.hoveredLink)
        XCTAssertTrue(store.highlightedIDs.isEmpty)
    }

    @MainActor
    func testConnectorOverlayAnimatesStrokeDrawFromSourceToTarget() throws {
        let arrow1 = AIAnnotationConnectorArrow(
            markID: "1",
            start: CGPoint(x: 120, y: 300),
            control1: CGPoint(x: 220, y: 320),
            control2: CGPoint(x: 340, y: 280),
            end: CGPoint(x: 420, y: 240),
            color: AIAnnotationColoring.RGB(.red)
        )
        let arrow2 = AIAnnotationConnectorArrow(
            markID: "2",
            start: CGPoint(x: 120, y: 300),
            control1: CGPoint(x: 240, y: 360),
            control2: CGPoint(x: 380, y: 420),
            end: CGPoint(x: 500, y: 460),
            color: AIAnnotationColoring.RGB(.blue)
        )

        let view = AIAnnotationConnectorOverlayView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.setArrows([arrow1, arrow2], origin: .zero, lineWidth: 2.75, animated: true)

        XCTAssertEqual(view.arrowLayers.count, 2, "Creates one layer container per connector arrow")
        for (index, container) in view.arrowLayers.enumerated() {
            let sublayers = try XCTUnwrap(container.sublayers)
            XCTAssertEqual(sublayers.count, 4, "Each arrow has casing, shaft, origin dot, and arrowhead layers")
            let casing = try XCTUnwrap(sublayers[0] as? CAShapeLayer)
            let shaft = try XCTUnwrap(sublayers[1] as? CAShapeLayer)
            let dot = sublayers[2]
            let head = try XCTUnwrap(sublayers[3] as? CAShapeLayer)

            let casingDraw = try XCTUnwrap(casing.animation(forKey: "drawStroke") as? CABasicAnimation)
            let shaftDraw = try XCTUnwrap(shaft.animation(forKey: "drawStroke") as? CABasicAnimation)
            XCTAssertEqual(casingDraw.keyPath, "strokeEnd")
            XCTAssertEqual(shaftDraw.keyPath, "strokeEnd")
            XCTAssertEqual(casingDraw.fromValue as? Double, 0.0)
            XCTAssertEqual(casingDraw.toValue as? Double, 1.0)
            XCTAssertEqual(shaftDraw.fromValue as? Double, 0.0)
            XCTAssertEqual(shaftDraw.toValue as? Double, 1.0)
            XCTAssertNotNil(shaftDraw.timingFunction)
            XCTAssertEqual(shaft.strokeEnd, 1.0, "Model value rests at fully drawn stroke")

            let dotScale = try XCTUnwrap(dot.animation(forKey: "scaleIn") as? CASpringAnimation)
            XCTAssertEqual(dotScale.keyPath, "transform.scale")
            XCTAssertEqual(dotScale.toValue as? Double, 1.0)

            let headScale = try XCTUnwrap(head.animation(forKey: "scaleIn") as? CASpringAnimation)
            XCTAssertEqual(headScale.keyPath, "transform.scale")
            XCTAssertEqual(headScale.fillMode, .backwards)
            XCTAssertGreaterThan(headScale.beginTime, shaftDraw.beginTime, "Arrowhead blooms as the shaft approaches the target")

            if index == 1 {
                let firstShaft = try XCTUnwrap(view.arrowLayers[0].sublayers?[1].animation(forKey: "drawStroke") as? CABasicAnimation)
                XCTAssertGreaterThan(shaftDraw.beginTime, firstShaft.beginTime, "Additional arrows stagger gently")
            }
        }

        // Static updates attach no draw animations.
        let arrow3 = AIAnnotationConnectorArrow(
            markID: "3",
            start: CGPoint(x: 100, y: 100),
            control1: CGPoint(x: 160, y: 120),
            control2: CGPoint(x: 220, y: 160),
            end: CGPoint(x: 280, y: 180),
            color: AIAnnotationColoring.RGB(.green)
        )
        view.setArrows([arrow3], origin: .zero, lineWidth: 2.75, animated: false)
        XCTAssertEqual(view.arrowLayers.count, 1)
        XCTAssertNil(view.arrowLayers[0].sublayers?[1].animation(forKey: "drawStroke"))

        // Geometry starts at the source point so strokeEnd 0->1 draws from hovered area to target.
        let geom = AIAnnotationConnectorRenderer.geometry(for: arrow1, origin: .zero, lineWidth: 2.75)
        XCTAssertEqual(geom.shaft.currentPoint.x, geom.shaftEnd.x, accuracy: 0.5)
        XCTAssertEqual(geom.shaft.currentPoint.y, geom.shaftEnd.y, accuracy: 0.5)
        XCTAssertEqual(geom.shaft.boundingBoxOfPath.contains(geom.start), true)
    }

    @MainActor
    func testConnectorMorphsOnScrollInsteadOfRestartingDrawAnimation() throws {
        let arrowInitial = AIAnnotationConnectorArrow(
            markID: "1",
            start: CGPoint(x: 120, y: 300),
            control1: CGPoint(x: 220, y: 320),
            control2: CGPoint(x: 340, y: 280),
            end: CGPoint(x: 420, y: 240),
            color: AIAnnotationColoring.RGB(.red)
        )
        let arrowScrolled = AIAnnotationConnectorArrow(
            markID: "1",
            start: CGPoint(x: 120, y: 340),
            control1: CGPoint(x: 220, y: 356),
            control2: CGPoint(x: 340, y: 300),
            end: CGPoint(x: 420, y: 240),
            color: AIAnnotationColoring.RGB(.red)
        )

        let view = AIAnnotationConnectorOverlayView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        view.updateArrows([arrowInitial], origin: .zero, lineWidth: 2.75, mode: .drawIn)
        let initialContainer = try XCTUnwrap(view.arrowLayers.first)
        XCTAssertNotNil(initialContainer.sublayers?[1].animation(forKey: "drawStroke"))

        // Clear drawStroke marker to verify morphing does not re-add it.
        initialContainer.sublayers?[1].removeAnimation(forKey: "drawStroke")
        view.updateArrows([arrowScrolled], origin: .zero, lineWidth: 2.75, mode: .morph)

        XCTAssertTrue(view.arrowLayers.first === initialContainer, "Morph reuses existing arrow layers")
        let shaft = try XCTUnwrap(initialContainer.sublayers?[1] as? CAShapeLayer)
        let dot = try XCTUnwrap(initialContainer.sublayers?[2])
        let head = try XCTUnwrap(initialContainer.sublayers?[3] as? CAShapeLayer)
        XCTAssertNil(shaft.animation(forKey: "drawStroke"), "Morph must not restart drawStroke animation")
        XCTAssertNotNil(shaft.animation(forKey: "morphPath"), "Morph animates shaft path smoothly")
        XCTAssertNotNil(dot.animation(forKey: "morphPosition"), "Morph animates origin dot position")
        XCTAssertNotNil(head.animation(forKey: "morphPosition"), "Morph animates arrowhead position")
        XCTAssertNotNil(head.animation(forKey: "morphPath"), "Morph animates arrowhead orientation")
    }

    func testReversedArrowGeometryAndMarkHitTest() throws {
        let display = CGRect(x: 0, y: 0, width: 1500, height: 900)
        let textRect = CGRect(x: 160, y: 480, width: 150, height: 18)
        let outerMark = AIAnnotation(id: "outer", display: 0, shape: .box(CGRect(x: 500, y: 200, width: 320, height: 320)), color: .blue)
        let innerMark = AIAnnotation(id: "inner", display: 0, shape: .box(CGRect(x: 600, y: 300, width: 100, height: 100)), color: .red)

        let reversed = try XCTUnwrap(AIAnnotationConnectorGeometry.reversedArrow(from: innerMark, to: textRect, displayFrame: display))
        let innerScreen = AIAnnotationGeometry.screenRect(AIAnnotationGeometry.rect(CGRect(x: 600, y: 300, width: 100, height: 100), in: display.size), display: display)
        XCTAssertLessThan(reversed.start.x, innerScreen.minX, "Reversed arrow starts just outside the mark border facing the text")
        XCTAssertGreaterThan(reversed.end.x, textRect.maxX, "Reversed arrow points cleanly at the underlined text edge")
        XCTAssertEqual(reversed.end.y, textRect.midY, accuracy: 0.5)

        let innerCenter = CGPoint(x: innerScreen.midX, y: innerScreen.midY)
        let hit = AIAnnotationConnectorGeometry.hitTest(screenPoint: innerCenter, in: [(outerMark, display), (innerMark, display)])
        XCTAssertEqual(hit?.mark.id, "inner", "Hit test prefers the smaller/more specific overlapping mark")

        let outsideHit = AIAnnotationConnectorGeometry.hitTest(screenPoint: CGPoint(x: 50, y: 50), in: [(outerMark, display), (innerMark, display)])
        XCTAssertNil(outsideHit)
    }

    @MainActor
    func testReverseArrowSettingDefaultsOnAndRequiresVisibleUnderline() async throws {
        _ = NSApplication.shared
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        XCTAssertTrue(prefs.reverseArrowOnAnnotationHover, "Reverse arrow setting defaults to on")
        prefs.reverseArrowOnAnnotationHover = false
        prefs.resetAdvanced()
        XCTAssertTrue(prefs.reverseArrowOnAnnotationHover, "Resetting advanced settings restores default on")

        let screen = try XCTUnwrap(NSScreen.main)
        let panelController = PanelController(preferences: prefs)
        panelController.show(rootView: AnyView(Color.clear.frame(width: 420, height: 360)), on: screen)
        defer { panelController.hide() }
        let kkPanel = try XCTUnwrap(panelController.panel)
        kkPanel.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 30, y: screen.visibleFrame.minY + 120))

        let store = AIAnnotationStore()
        let controller = AIAnnotationController(store: store, panelController: panelController)
        defer { controller.hide() }

        let msgID = UUID()
        let m1 = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 680, y: 450, width: 140, height: 90)), color: .red, label: "linked mark")
        let m2 = AIAnnotation(id: "2", display: 0, shape: .box(CGRect(x: 560, y: 760, width: 120, height: 90)), color: .blue, label: "unlinked mark")
        store.register(.init(messageID: msgID, marks: [m1, m2], displays: [CapturedDisplay(screen: screen)], images: [], phase: .ready(.verified), codes: []))
        controller.show(msgID)

        let linkRect = CGRect(x: kkPanel.frame.minX + 60, y: kkPanel.frame.midY + 20, width: 130, height: 18)
        let providerToken = ObjectIdentifier(store)
        store.registerLinkTargetProvider(providerToken) {
            [AIAnnotationStore.LinkTarget(messageID: msgID, linkKey: "b0.mark0", markIDs: ["1"], screenRect: linkRect)]
        }
        defer { store.unregisterLinkTargetProvider(providerToken) }

        // Hovering a mark with NO corresponding underline shows no reversed arrow.
        store.highlight("2", messageID: msgID)
        XCTAssertTrue(controller.activeConnectorArrows.isEmpty)
        XCTAssertNil(store.reverseHighlightedLinkKey)

        // Hovering a mark WITH a visible underline draws the reversed arrow pointing to the underline.
        store.highlight("1", messageID: msgID)
        XCTAssertEqual(controller.activeConnectorArrows.count, 1)
        XCTAssertEqual(store.reverseHighlightedLinkKey, "b0.mark0")
        let arrow = try XCTUnwrap(controller.activeConnectorArrows.first)
        XCTAssertGreaterThan(arrow.end.x, linkRect.maxX, "Arrowhead points to the underlined response text")
        XCTAssertGreaterThan(arrow.start.x, arrow.end.x, "Arrow originates at the screen mark")

        // Turning off the setting hides the reversed arrow immediately.
        store.reverseArrowOnAnnotationHover = false
        XCTAssertTrue(controller.activeConnectorArrows.isEmpty)
        XCTAssertNil(store.reverseHighlightedLinkKey)

        // Re-enabling brings it back.
        store.reverseArrowOnAnnotationHover = true
        XCTAssertEqual(controller.activeConnectorArrows.count, 1)
        XCTAssertEqual(store.reverseHighlightedLinkKey, "b0.mark0")

        // Hovering the same link while scrolling keeps the existing connector panel and morphs in place.
        store.highlight(nil, messageID: msgID)
        XCTAssertTrue(controller.activeConnectorArrows.isEmpty)
        store.setLinkHover(.init(messageID: msgID, linkKey: "b0.mark0", markIDs: ["1"], sourceRect: linkRect))
        let originalPanel = try XCTUnwrap(controller.connectorPanels.first)
        let originalView = try XCTUnwrap(originalPanel.contentView as? AIAnnotationConnectorOverlayView)
        let originalLayer = try XCTUnwrap(originalView.arrowLayers.first)
        originalLayer.sublayers?[1].removeAnimation(forKey: "drawStroke")

        let scrolledRect = linkRect.offsetBy(dx: 0, dy: 24)
        store.setLinkHover(.init(messageID: msgID, linkKey: "b0.mark0", markIDs: ["1"], sourceRect: scrolledRect))
        XCTAssertTrue(controller.connectorPanels.first === originalPanel, "Reuses connector panel while scrolling")
        XCTAssertTrue(originalView.arrowLayers.first === originalLayer, "Reuses arrow layers while scrolling")
        XCTAssertNil(originalLayer.sublayers?[1].animation(forKey: "drawStroke"), "Does not spam draw-in animation on scroll")
        XCTAssertNotNil(originalLayer.sublayers?[1].animation(forKey: "morphPath"), "Morphs arrow smoothly on scroll")
    }

    @MainActor
    func testHoveringLinkShowsConnectorOverlayAboveKKAndHighlightsAllTargetMarks() async throws {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let panelController = PanelController(preferences: prefs)
        panelController.show(rootView: AnyView(Color.clear.frame(width: 420, height: 360)), on: screen)
        defer { panelController.hide() }
        let kkPanel = try XCTUnwrap(panelController.panel)
        kkPanel.setFrameOrigin(NSPoint(x: screen.visibleFrame.minX + 30, y: screen.visibleFrame.minY + 120))

        let store = AIAnnotationStore()
        let controller = AIAnnotationController(store: store, panelController: panelController)
        defer { controller.hide() }

        let msgID = UUID()
        let m1 = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 680, y: 450, width: 140, height: 90)), color: .red, label: "shared mutated twice")
        let m2 = AIAnnotation(id: "2", display: 0, shape: .box(CGRect(x: 560, y: 760, width: 120, height: 90)), color: .red, label: "deepest frame, no row yet")
        store.register(.init(messageID: msgID, marks: [m1, m2], displays: [CapturedDisplay(screen: screen)], images: [], phase: .ready(.verified), codes: []))
        controller.show(msgID)
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(controller.connectorPanels.isEmpty)

        // Simulate hovering an inline link referencing both marks inside kk's window.
        let sourceRect = CGRect(x: kkPanel.frame.minX + 60, y: kkPanel.frame.midY + 20, width: 130, height: 18)
        store.setLinkHover(.init(messageID: msgID, linkKey: "b0.mark0", markIDs: ["1", "2"], sourceRect: sourceRect))

        XCTAssertEqual(controller.activeConnectorArrows.count, 2, "Draws one arrow per referenced annotation")
        XCTAssertEqual(store.highlightedIDs, ["1", "2"], "Highlights every referenced mark")
        let connector = try XCTUnwrap(controller.connectorPanels.first)
        XCTAssertTrue(connector.ignoresMouseEvents, "Connector overlay never steals mouse hover")
        XCTAssertGreaterThan(connector.level.rawValue, kkPanel.level.rawValue, "Connector arrow draws above kk so it starts at the text snippet")

        if let directory = ProcessInfo.processInfo.environment["KK_RENDER_DIR"],
           let view = connector.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.layoutSubtreeIfNeeded()
            view.cacheDisplay(in: view.bounds, to: rep)
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("connector-arrows.png"))
        }

        store.clearLinkHover(linkKey: "b0.mark0")
        XCTAssertTrue(controller.connectorPanels.isEmpty, "Connector overlay disappears on hover exit")
        XCTAssertTrue(controller.activeConnectorArrows.isEmpty)
        XCTAssertTrue(store.highlightedIDs.isEmpty)
    }

    @MainActor
    func testInlineCodeAndDottedMarkLinksRenderInLightAndDarkMode() async throws {
        _ = NSApplication.shared
        let store = AIAnnotationStore()
        let msgID = UUID()
        let m1 = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 680, y: 450, width: 140, height: 90)), color: .red, label: "shared mutated twice")
        let m2 = AIAnnotation(id: "2", display: 0, shape: .box(CGRect(x: 560, y: 760, width: 120, height: 90)), color: .red, label: "deepest frame, no row yet")
        store.register(.init(messageID: msgID, marks: [m1, m2], displays: [], images: [], phase: .ready(.verified), codes: []))
        store.markVisible(msgID)

        let sample = """
        Yes — that's essentially correct.

        Walkthrough at the moment the deepest call has just evaluated `i == len(data)` on line 2:

        - [`shared`](kk-mark:1) is the original list containing `4`, and is [mutated twice](kk-mark:1):
          - first call appends `0`
          - second call appends `1`
          So `id1 = [4, 0, 1]`. You have that mutation right.
        - `row = row + [9]` does **not** mutate that list — it creates a new list and rebinds `row`.
        - The [deepest frame](kk-mark:2) correctly has only `data: id3` and `i: 2` — no `row` yet.
        - You can also hover [both highlighted regions](kk-mark:1,2) at once.
        """

        for scheme in [ColorScheme.light, .dark] {
            let content = ResponseView(markdown: sample, isStreaming: false, textSize: 14, messageID: msgID)
                .padding(16)
                .frame(width: 440)
                .background(scheme == .dark ? Color(nsColor: .windowBackgroundColor) : Color.white)
                .environment(\.colorScheme, scheme)
                .environment(\.kkDiagramAccent, NSColor.systemPurple)
                .environment(\.kkScreenAnnotations, store)
            let host = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: CGSize(width: 440, height: 420)), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFront(nil)
            defer { window.close() }
            try await Task.sleep(for: .milliseconds(200))
            host.layoutSubtreeIfNeeded()
            let size = host.fittingSize
            window.setContentSize(size)
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()

            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)

            // Verify hover trackers were mounted and populated hit rects for the dotted-underline links.
            func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
            let trackers = descendants(host).compactMap { $0 as? HoverTrackerNSView }
            XCTAssertGreaterThanOrEqual(trackers.count, 3, "Each paragraph/list item with mark links mounts a hover tracker")
            let sliceCount = trackers.compactMap { $0.hitMap?.allSlices().count }.reduce(0, +)
            XCTAssertGreaterThanOrEqual(sliceCount, 4, "Every mark link registers a hit rect")

            if let directory = ProcessInfo.processInfo.environment["KK_RENDER_DIR"] {
                try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
                let filename = scheme == .dark ? "inline-code-and-links-dark.png" : "inline-code-and-links-light.png"
                try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: directory).appendingPathComponent(filename))
            }
        }
    }

    func testPromptGuidanceExplainsMarkLinksAndPreservesIDs() {
        let guidance = KKCopy.systemPrompt(diagrams: true, screenAnnotations: 1)
        XCTAssertTrue(guidance.contains("kk-mark:"), "Screen annotation guidance teaches inline mark links")
        XCTAssertTrue(guidance.contains("kk-mark:1,2"), "Guidance shows linking to multiple marks")
        XCTAssertTrue(KKCopy.screenAnnotationVerificationPrompt.contains("\"id\""), "Verification keeps mark ids stable")
    }
}
