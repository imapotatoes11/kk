import AppKit
import SwiftUI
import XCTest
@testable import kk

final class ScreenAnnotationParserTests: XCTestCase {
    func testParsesEveryKindWithDefaults() throws {
        let json = """
        {"annotations": [
          {"id": "save", "kind": "box", "rect": [100, 200, 300, 260], "label": "Save button", "color": "blue", "step": 1},
          {"kind": "ellipse", "rect": [500, 500, 540, 540]},
          {"kind": "arrow", "from": [800, 100], "to": [600, 220], "label": "Click here"},
          {"kind": "point", "point": [10, 990], "display": 1}
        ]}
        """
        let marks = try XCTUnwrap(AIAnnotationParser.parse(json))
        XCTAssertEqual(marks.count, 4)
        XCTAssertEqual(marks[0].id, "save")
        XCTAssertEqual(marks[0].shape, .box(CGRect(x: 100, y: 200, width: 200, height: 60)))
        XCTAssertEqual(marks[0].color, .blue)
        XCTAssertTrue(marks[0].colorChosen)
        XCTAssertEqual(marks[0].step, 1)
        XCTAssertEqual(marks[1].id, "2", "Missing ids are numbered")
        XCTAssertEqual(marks[1].color, .red, "Red by default")
        XCTAssertFalse(marks[1].colorChosen)
        XCTAssertEqual(marks[2].shape, .arrow(from: CGPoint(x: 800, y: 100), to: CGPoint(x: 600, y: 220)))
        XCTAssertEqual(marks[2].target, CGPoint(x: 600, y: 220), "An arrow points at its tip")
        XCTAssertEqual(marks[3].display, 1)
    }

    func testForgivingInput() throws {
        // JSON5 trailing commas and comments, a bare array, aliases, inferred kinds, inverted
        // corners, 0–1 fractions, out-of-range values, and string numbers.
        let json = """
        [
          // the first one
          {"type": "rectangle", "box": [300, 400, 100, 200],},
          {"shape": "circle", "center": {"x": 0.5, "y": 0.25}},
          {"rect": {"x": 900, "y": 950, "width": 300, "height": 300}},
          {"from": ["10", "20"], "to": [30, 40]},
          {"kind": "pin", "at": [-50, 2000], "color": "Magenta"},
          {"kind": "box", "rect": [500, 500, 501, 500]},
          {"kind": "arrow", "from": [5, 5], "to": [6, 6]},
        ]
        """
        let marks = try XCTUnwrap(AIAnnotationParser.parse(json))
        XCTAssertEqual(marks.count, 7)
        XCTAssertEqual(marks[0].shape, .box(CGRect(x: 100, y: 200, width: 200, height: 200)), "Corners are normalized")
        XCTAssertEqual(marks[1].shape, .ellipse(CGRect(x: 480, y: 230, width: 40, height: 40)), "Fractions scale to 0–1000")
        XCTAssertEqual(marks[2].shape, .box(CGRect(x: 900, y: 950, width: 100, height: 50)), "Clamped to the capture")
        XCTAssertEqual(marks[3].shape, .arrow(from: CGPoint(x: 10, y: 20), to: CGPoint(x: 30, y: 40)))
        XCTAssertEqual(marks[4].shape, .point(CGPoint(x: 0, y: 1000)))
        XCTAssertEqual(marks[4].color, .red, "Unknown colors fall back to red")
        XCTAssertGreaterThanOrEqual(marks[5].bounds.width, 8, "Tiny boxes stay visible")
        XCTAssertGreaterThanOrEqual(marks[5].bounds.height, 8)
        XCTAssertEqual(marks[6].shape, .point(CGPoint(x: 6, y: 6)), "A zero-length arrow becomes a point")
    }

    func testLimitsUniqueIDsAndUnreadableInput() throws {
        let many = "[" + (0..<20).map { _ in "{\"id\": \"a\", \"point\": [1, 1]}" }.joined(separator: ",") + "]"
        let marks = try XCTUnwrap(AIAnnotationParser.parse(many))
        XCTAssertEqual(marks.count, AIAnnotationParser.limit)
        XCTAssertEqual(Set(marks.map(\.id)).count, marks.count, "Ids are unique")
        XCTAssertNil(AIAnnotationParser.parse("not json"))
        XCTAssertEqual(AIAnnotationParser.parse("{\"note\": 1}"), [])
        XCTAssertEqual(AIAnnotationParser.parse("[{\"kind\": \"box\"}]"), [], "Marks without coordinates are skipped")
    }

    func testBlocksVerdictsStrippingAndRewriting() throws {
        let answer = """
        Click **Export**.

        ```kk-annotate
        {"annotations": [{"kind": "box", "rect": [10, 10, 50, 50]}]}
        ```

        Then confirm.

        ```kk-annotate
        {"annotations": [{"kind": "point", "point": [70, 70]}]}
        ```
        """
        XCTAssertEqual(AIAnnotationParser.blocks(in: answer).count, 2)
        XCTAssertEqual(AIAnnotationParser.annotations(in: answer).count, 2)
        XCTAssertTrue(AIAnnotationParser.blocks(in: "```kk-annotate\n{\"annotations\": []").isEmpty, "Unclosed blocks are incomplete")

        XCTAssertEqual(AIAnnotationParser.stripping(answer), "Click **Export**.\n\nThen confirm.")
        XCTAssertEqual(AIAnnotationParser.stripping("Done.\n\n```kk-annotate\n{\"annotations\": [{\"ki"), "Done.", "A stopped answer's partial block")
        XCTAssertEqual(AIAnnotationParser.stripping("No marks."), "No marks.")

        let moved = [AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 12, y: 14, width: 40, height: 40)), color: .green, label: "The \"button\"", step: 2, colorChosen: true)]
        let rewritten = AIAnnotationParser.replacingBlocks(in: answer, with: moved)
        XCTAssertEqual(AIAnnotationParser.blocks(in: rewritten).count, 1, "Later blocks are folded into the first")
        XCTAssertEqual(AIAnnotationParser.annotations(in: rewritten), moved, "Written JSON reads back the same")
        XCTAssertTrue(rewritten.hasPrefix("Click **Export**.") && rewritten.contains("Then confirm."))

        XCTAssertEqual(AIAnnotationParser.verdict("OK"), .confirmed)
        XCTAssertEqual(AIAnnotationParser.verdict("ok."), .confirmed)
        XCTAssertEqual(AIAnnotationParser.verdict("{\"status\": \"ok\"}"), .confirmed)
        XCTAssertEqual(AIAnnotationParser.verdict("All marks look correct."), .confirmed)
        XCTAssertEqual(AIAnnotationParser.verdict("```kk-annotate\n[{\"point\": [5, 5]}]\n```"),
                       .corrected([AIAnnotation(id: "1", display: 0, shape: .point(CGPoint(x: 5, y: 5)), color: .red)]))
        XCTAssertEqual(AIAnnotationParser.verdict("I'm not sure what you mean by that image."), .unclear)
    }

    func testCoordinateMapping() {
        let size = CGSize(width: 1512, height: 982)
        XCTAssertEqual(AIAnnotationGeometry.point(CGPoint(x: 0, y: 0), in: size), CGPoint(x: 0, y: 982), "Top-left maps to the canvas top")
        XCTAssertEqual(AIAnnotationGeometry.point(CGPoint(x: 1000, y: 1000), in: size), CGPoint(x: 1512, y: 0))
        let rect = AIAnnotationGeometry.rect(CGRect(x: 100, y: 100, width: 400, height: 200), in: size)
        XCTAssertEqual(rect.minX, 151.2, accuracy: 0.01)
        XCTAssertEqual(rect.maxY, 883.8, accuracy: 0.01, "y is flipped for the bottom-left origin")
        XCTAssertEqual(rect.height, 196.4, accuracy: 0.01)
        let back = AIAnnotationGeometry.normalized(rect, in: size)
        XCTAssertEqual(back.minX, 100, accuracy: 0.01)
        XCTAssertEqual(back.minY, 100, accuracy: 0.01)
        // A second display to the left of and below the main one.
        let secondary = CGRect(x: -1920, y: -300, width: 1920, height: 1080)
        let global = AIAnnotationGeometry.screenRect(AIAnnotationGeometry.rect(CGRect(x: 0, y: 0, width: 500, height: 500), in: secondary.size), display: secondary)
        XCTAssertEqual(global, CGRect(x: -1920, y: 240, width: 960, height: 540))
    }

    @MainActor
    func testMatchingDisplaysRequiresTheCapturedGeometry() throws {
        let screen = try XCTUnwrap(NSScreen.main)
        let display = CapturedDisplay(screen: screen)
        XCTAssertTrue(AIAnnotationController.screen(matching: display) === screen)
        let moved = CapturedDisplay(displayID: display.displayID, frame: screen.frame.offsetBy(dx: 100, dy: 0), name: display.name)
        XCTAssertNil(AIAnnotationController.screen(matching: moved), "A display that moved or changed resolution isn't used")
    }
}

final class ScreenAnnotationRenderingTests: XCTestCase {
    private func image(width: Int, height: Int, gray: CGFloat = 1) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    private func color(_ image: CGImage, x: Int, yFromTop: Int) -> NSColor {
        NSBitmapImageRep(cgImage: image).colorAt(x: x, y: yFromTop)!.usingColorSpace(.sRGB)!
    }

    func testPreviewDrawsMarksWhereTheyBelong() throws {
        let base = image(width: 1000, height: 600)
        let marks = [AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 200, y: 500, width: 200, height: 200)), color: .blue)]
        let drawn = try XCTUnwrap(AIAnnotationRenderer.preview(marks, on: base, displayWidth: 1000))
        // The box's top edge is at y = 500/1000 of the height, measured from the top.
        let edge = color(drawn, x: 300, yFromTop: 300 - 2)
        XCTAssertGreaterThan(edge.blueComponent, 0.6)
        XCTAssertLessThan(edge.redComponent, 0.4)
        let outside = color(drawn, x: 100, yFromTop: 100)
        XCTAssertGreaterThan(outside.redComponent, 0.95, "Untouched pixels stay as captured")
    }

    @MainActor
    func testPreviewPopoverShowsMarksNearTheBottomOfTheCapture() async throws {
        _ = NSApplication.shared
        let panel = KKPanel(contentRect: CGRect(x: 80, y: 300, width: 460, height: 320),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.orderFrontRegardless()
        defer { panel.close() }
        let anchor = try XCTUnwrap(panel.contentView)

        for size in [CGSize(width: 1000, height: 650), CGSize(width: 650, height: 1000)] {
            let capture = try ImageProcessor.jpegData(from: image(width: Int(size.width), height: Int(size.height)))
            let mark = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 200, y: 780, width: 600, height: 100)), color: .blue)
            let entry = AIAnnotationStore.Entry(messageID: UUID(), marks: [mark], displays: [], images: [capture],
                                                phase: .ready(.verified), codes: [])
            let content = NSHostingController(rootView: ScreenAnnotationPreview(entry: entry, marks: [mark]))
            let popover = NSPopover()
            popover.animates = false
            popover.contentViewController = content
            popover.show(relativeTo: CGRect(x: 240, y: 140, width: 50, height: 20), of: anchor, preferredEdge: .minY)
            defer { popover.close() }

            XCTAssertGreaterThan(popover.contentSize.height, 120, "The popover needs a viewport before its capture loads")
            try await Task.sleep(for: .milliseconds(250))
            let view = content.view
            view.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let showsMark = stride(from: 0, to: bitmap.pixelsHigh, by: 2).contains { y in
                stride(from: 0, to: bitmap.pixelsWide, by: 4).contains { x in
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return pixel.blueComponent > 0.6 && pixel.blueComponent - pixel.redComponent > 0.35
                }
            }
            XCTAssertTrue(showsMark, "The mark near the bottom of the \(Int(size.width))×\(Int(size.height)) capture should be visible")
        }
    }

    func testVerificationImageAddsRulersAndIDs() throws {
        let base = image(width: 1600, height: 1000, gray: 0.2)
        let marks = [AIAnnotation(id: "7", display: 0, shape: .arrow(from: CGPoint(x: 100, y: 100), to: CGPoint(x: 500, y: 500)), color: .red, label: "Here")]
        let drawn = try XCTUnwrap(AIAnnotationRenderer.verificationImage(marks, on: base, displayWidth: 800))
        // Keep the exact original dimensions so verification never shifts the model's coordinate frame.
        XCTAssertEqual(drawn.width, 1600)
        XCTAssertEqual(drawn.height, 1000)
        // Untouched interior pixel remains dark gray; top-left area contains the ruler overlay pill/ticks.
        XCTAssertLessThan(color(drawn, x: 850, yFromTop: 750).redComponent, 0.35)
        let hasRulerInk = stride(from: 0, to: 120, by: 2).contains { y in
            stride(from: 100, to: 220, by: 2).contains { x in color(drawn, x: x, yFromTop: y).redComponent > 0.7 }
        }
        XCTAssertTrue(hasRulerInk, "Ruler labels/ticks are overlaid directly on the capture")
        if let directory = ProcessInfo.processInfo.environment["KK_RENDER_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("marks-verification.png"))
        }
    }

    func testEnhancedShapesParseRoundTripAndRender() throws {
        let json = """
        {"annotations": [
          {"id": "c1", "kind": "check", "point": [200, 300]},
          {"id": "x1", "kind": "x", "point": [400, 300], "size": 44},
          {"id": "t1", "kind": "text", "point": [600, 300], "text": "Fix this sign\\nShould be +", "color": "blue"},
          {"id": "a1", "kind": "arrow", "from": [150, 700], "to": [850, 700], "control": [500, 520], "label": "Link"},
          {"id": "a2", "kind": "curved_arrow", "from": [100, 200], "to": [900, 200]},
          {"id": "a3", "kind": "arrow", "from": [0.1, 0.2], "to": [0.8, 0.4], "control": [0.4, 0.1]}
        ]}
        """
        let marks = try XCTUnwrap(AIAnnotationParser.parse(json))
        XCTAssertEqual(marks.count, 6)
        XCTAssertEqual(marks[0].shape, .check(CGPoint(x: 200, y: 300), size: 32))
        XCTAssertEqual(marks[0].color, .green, "Checks default to green")
        XCTAssertFalse(marks[0].colorChosen)
        XCTAssertEqual(marks[1].shape, .cross(CGPoint(x: 400, y: 300), size: 44))
        XCTAssertEqual(marks[1].color, .red, "X marks default to red")
        XCTAssertEqual(marks[2].shape, .text(at: CGPoint(x: 600, y: 300), text: "Fix this sign\nShould be +"))
        XCTAssertNil(marks[2].label, "Text marks don't duplicate their body as a pill label")
        XCTAssertEqual(marks[2].chipText, "Fix this sign\nShould be +")
        XCTAssertEqual(marks[3].shape, .arrow(from: CGPoint(x: 150, y: 700), to: CGPoint(x: 850, y: 700), control: CGPoint(x: 500, y: 520)))
        if case .arrow(_, _, let control) = marks[4].shape {
            XCTAssertNotNil(control, "curved_arrow generates a bend point automatically")
        } else {
            return XCTFail("Expected curved arrow")
        }
        XCTAssertEqual(marks[5].shape, .arrow(from: CGPoint(x: 100, y: 200), to: CGPoint(x: 800, y: 400), control: CGPoint(x: 400, y: 100)),
                       "Fractional coordinates scale control points too")

        // Round-trip serialization preserves curved arrows, text, check/x sizes, and colorChosen.
        let roundTripped = try XCTUnwrap(AIAnnotationParser.parse(AIAnnotationParser.json(for: marks)))
        XCTAssertEqual(roundTripped, marks)

        // Render all enhanced shapes onto a blank canvas and verify every mark draws visible ink.
        let base = image(width: 1200, height: 800, gray: 1)
        let drawn = try XCTUnwrap(AIAnnotationRenderer.preview(marks, on: base, displayWidth: 1200))
        if let directory = ProcessInfo.processInfo.environment["KK_RENDER_DIR"] {
            try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
            try NSBitmapImageRep(cgImage: drawn).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("marks-enhanced.png"))
        }
        func hasColor(in rect: CGRect, matching predicate: (NSColor) -> Bool) -> Bool {
            stride(from: Int(rect.minY), to: Int(rect.maxY), by: 2).contains { y in
                stride(from: Int(rect.minX), to: Int(rect.maxX), by: 2).contains { x in
                    predicate(color(drawn, x: x, yFromTop: y))
                }
            }
        }
        XCTAssertTrue(hasColor(in: CGRect(x: 200, y: 200, width: 80, height: 80)) { $0.greenComponent > 0.6 && $0.redComponent < 0.45 }, "Checkmark renders in green")
        XCTAssertTrue(hasColor(in: CGRect(x: 440, y: 200, width: 80, height: 80)) { $0.redComponent > 0.7 && $0.greenComponent < 0.45 }, "X mark renders in red")
        XCTAssertTrue(hasColor(in: CGRect(x: 640, y: 200, width: 160, height: 80)) { $0.blueComponent > 0.7 && $0.redComponent < 0.4 }, "Text note renders in blue")
        // Curved arrow apex at t=0.5 between (150,700) and (850,700) with control (500,520) is y = 610.
        XCTAssertTrue(hasColor(in: CGRect(x: 560, y: 470, width: 80, height: 40)) { $0.redComponent > 0.7 && $0.greenComponent < 0.45 }, "Curved arrow arcs through its midpoint")

        // Connector geometry supports check, cross, and text shapes.
        let display = CGRect(x: 0, y: 0, width: 1200, height: 800)
        let source = CGRect(x: 40, y: 200, width: 120, height: 24)
        for mark in [marks[0], marks[1], marks[2]] {
            XCTAssertNotNil(AIAnnotationConnectorGeometry.arrow(from: source, to: mark, displayFrame: display))
        }

        // Footprints cover the curved arrow's apex rather than just the straight chord.
        let footprints = AIAnnotationRenderer.footprints([marks[3]], size: display.size)
        let apexCG = AIAnnotationGeometry.point(CGPoint(x: 500, y: 610), in: display.size)
        XCTAssertTrue(footprints.contains { $0.contains(apexCG) })

        // Text note layout does not emit a duplicate pill label.
        let layout = AIAnnotationRenderer.layout([marks[2]], size: display.size, style: .init())
        XCTAssertNotNil(layout.shapes["t1"])
        XCTAssertNil(layout.labels["t1"])

        // System guidance advertises the new kinds.
        let guidance = KKCopy.screenAnnotationGuidance(displays: 1)
        XCTAssertTrue(guidance.contains("\"check\""))
        XCTAssertTrue(guidance.contains("\"x\""))
        XCTAssertTrue(guidance.contains("\"text\""))
        XCTAssertTrue(guidance.contains("\"control\""))
    }

    func testLabelsStayOnCanvasAndApart() {
        let size = CGSize(width: 800, height: 500)
        let marks = (0..<4).map { index in
            AIAnnotation(id: "\(index)", display: 0, shape: .point(CGPoint(x: 990, y: 5 + CGFloat(index) * 10)), color: .orange, label: "Long label number \(index)")
        }
        let layout = AIAnnotationRenderer.layout(marks, size: size, style: .init())
        let labels = Array(layout.labels.values)
        XCTAssertEqual(labels.count, 4)
        for label in labels { XCTAssertTrue(CGRect(origin: .zero, size: size).contains(label), "\(label) stays on screen") }
        for (index, label) in labels.enumerated() {
            for other in labels.dropFirst(index + 1) { XCTAssertFalse(label.intersects(other), "Labels don't stack on each other") }
        }
    }

    func testStalenessDetectsChangesUnderMarksOnly() {
        let original = image(width: 400, height: 250, gray: 1)
        XCTAssertFalse(AIAnnotationStaleness.changed(original: original, current: image(width: 800, height: 500, gray: 1), regions: [CGRect(x: 0, y: 0, width: 500, height: 500)]),
                       "The same screen at another resolution hasn't changed")
        let context = CGContext(data: nil, width: 400, height: 250, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 250))
        context.setFillColor(CGColor(gray: 0, alpha: 1)); context.fill(CGRect(x: 300, y: 0, width: 100, height: 60)) // bottom-right
        let changed = context.makeImage()!
        XCTAssertTrue(AIAnnotationStaleness.changed(original: original, current: changed, regions: [CGRect(x: 750, y: 760, width: 250, height: 240)]))
        XCTAssertFalse(AIAnnotationStaleness.changed(original: original, current: changed, regions: [CGRect(x: 0, y: 0, width: 300, height: 300)]))
    }
}

final class PanelDodgingTests: XCTestCase {
    let bounds = CGRect(x: 0, y: 0, width: 1500, height: 900)

    func testClearPanelStaysPut() {
        let current = CGRect(x: 100, y: 100, width: 600, height: 400)
        let result = PanelDodging.frame(current: current, bounds: bounds, avoiding: [CGRect(x: 1000, y: 700, width: 50, height: 50)], minimum: CGSize(width: 360, height: 220))
        XCTAssertEqual(result, PanelDodging.Result(frame: current, overlap: 0))
    }

    func testMovesToTheNearestClearSpotKeepingItsSize() {
        let current = CGRect(x: 450, y: 250, width: 600, height: 400)
        let mark = CGRect(x: 700, y: 400, width: 80, height: 40)
        let result = PanelDodging.frame(current: current, bounds: bounds, avoiding: [mark], minimum: CGSize(width: 360, height: 220))
        XCTAssertEqual(result.overlap, 0)
        XCTAssertEqual(result.frame.size, current.size)
        XCTAssertFalse(result.frame.intersects(mark.insetBy(dx: -PanelDodging.clearance, dy: -PanelDodging.clearance)))
        XCTAssertTrue(bounds.contains(result.frame))
        XCTAssertLessThan(hypot(result.frame.midX - current.midX, result.frame.midY - current.midY), 500, "Stays near where it was")
    }

    func testShrinksWhenOnlyASmallerWindowFits() {
        // Marks across the middle band leave only short strips above and below.
        let marks = [CGRect(x: 0, y: 260, width: 1500, height: 380)]
        let current = CGRect(x: 400, y: 200, width: 600, height: 500)
        let result = PanelDodging.frame(current: current, bounds: bounds, avoiding: marks, minimum: CGSize(width: 360, height: 220))
        XCTAssertEqual(result.overlap, 0)
        XCTAssertLessThan(result.frame.height, current.height)
        XCTAssertGreaterThanOrEqual(result.frame.height, 220)
    }

    func testCoversAsLittleAsPossibleWhenNothingIsClear() {
        let marks = [CGRect(x: 0, y: 0, width: 1500, height: 880)]
        let current = CGRect(x: 400, y: 200, width: 600, height: 500)
        let result = PanelDodging.frame(current: current, bounds: bounds, avoiding: marks, minimum: CGSize(width: 360, height: 220))
        XCTAssertGreaterThan(result.overlap, 0)
        XCTAssertLessThan(result.overlap, PanelDodging.overlap(current, marks.map { $0.insetBy(dx: -12, dy: -12) }))
    }
}

final class ScreenAnnotationFlowTests: XCTestCase {
    private static let answer = """
    Click the Export button.

    ```kk-annotate
    {"annotations": [{"id": "1", "kind": "box", "rect": [100, 100, 200, 160], "label": "Export"}]}
    ```
    """

    @MainActor
    private func makeChat(verify: Bool = true) throws -> (ChatController, Preferences) {
        _ = NSApplication.shared
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        prefs.baseURL = "https://fixture.invalid/v1"
        prefs.screenAnnotationsEnabled = true
        prefs.verifyScreenAnnotations = verify
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MarksProtocol.self]
        let context = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        let image = context.makeImage()!
        let snapshot = ScreenSnapshot(image: image, data: try ImageProcessor.jpegData(from: image))
        let chat = ChatController(preferences: prefs, keychain: TestKeychain(), captureService: ScreenCaptureService(permissionCheck: { true }),
                                  apiClient: OpenAICompatibleClient(session: URLSession(configuration: config)), capture: { _ in snapshot })
        MarksProtocol.reset()
        return (chat, prefs)
    }

    @MainActor
    private func capture(_ chat: ChatController) async throws {
        chat.beginCapture(for: try XCTUnwrap(NSScreen.main))
        try await waitUntil { if case .ready = chat.screenContextState { true } else { false } }
    }

    @MainActor
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition())
    }

    @MainActor
    func testConfirmedMarksAreCheckedOnceThenShown() async throws {
        let (chat, _) = try makeChat()
        var shown: [UUID] = []
        chat.screenAnnotations.onShow = { shown.append($0) }
        MarksProtocol.answer = Self.answer
        MarksProtocol.checkReplies = ["OK"]
        try await capture(chat)
        chat.prompt = "where is export?"
        chat.submit()
        try await waitUntil { !chat.isStreaming }
        let id = try XCTUnwrap(chat.messages.last?.id)
        XCTAssertEqual(chat.screenAnnotations.entries[id]?.phase, .ready(.verified))
        XCTAssertEqual(shown, [id], "Marks appear once checked")
        XCTAssertEqual(MarksProtocol.requests.count, 2)
        XCTAssertTrue(MarksProtocol.requests[0].contains("kk-annotate"), "The guidance is sent when a capture is attached")
        let check = MarksProtocol.requests[1]
        XCTAssertTrue(check.contains("proposed marks"), "The check explains the drawn marks")
        XCTAssertEqual(check.components(separatedBy: ";base64,").count - 1, 2, "The original capture plus the capture with marks")
        XCTAssertTrue(check.contains("Click the Export button."), "The check includes the answer")
        XCTAssertEqual(chat.screenAnnotations.entries[id]?.displays.first?.frame, NSScreen.main?.frame)
        XCTAssertFalse(chat.clipboardTranscript.contains("kk-annotate"), "Coordinates aren't copied")
    }

    @MainActor
    func testSmallCorrectionReplacesMarksWithoutAnotherRound() async throws {
        let (chat, _) = try makeChat()
        MarksProtocol.answer = Self.answer
        MarksProtocol.checkReplies = ["```kk-annotate\n{\"annotations\": [{\"id\": \"1\", \"kind\": \"box\", \"rect\": [110, 104, 210, 164], \"label\": \"Export\"}]}\n```"]
        try await capture(chat)
        chat.prompt = "where?"
        chat.submit()
        try await waitUntil { !chat.isStreaming }
        let message = try XCTUnwrap(chat.messages.last)
        XCTAssertEqual(chat.screenAnnotations.entries[message.id]?.phase, .ready(.corrected))
        XCTAssertEqual(chat.screenAnnotations.entries[message.id]?.marks.first?.shape, .box(CGRect(x: 110, y: 104, width: 100, height: 60)))
        XCTAssertTrue(message.content.contains("[110, 104, 210, 164]"), "Follow-ups and copies use the corrected marks")
        XCTAssertNotNil(chat.screenAnnotations.entry(forCode: AIAnnotationParser.blocks(in: message.content)[0].code), "The card finds the rewritten block")
        XCTAssertEqual(MarksProtocol.requests.count, 2)
    }

    @MainActor
    func testLargeCorrectionGetsOneMoreLook() async throws {
        let (chat, _) = try makeChat()
        MarksProtocol.answer = Self.answer
        MarksProtocol.checkReplies = ["```kk-annotate\n[{\"id\": \"1\", \"kind\": \"box\", \"rect\": [600, 600, 700, 660]}]\n```", "OK"]
        try await capture(chat)
        chat.prompt = "where?"
        chat.submit()
        try await waitUntil { !chat.isStreaming }
        XCTAssertEqual(MarksProtocol.requests.count, 3, "Answer, check, and a recheck after a large move")
        XCTAssertEqual(chat.screenAnnotations.entries[try XCTUnwrap(chat.messages.last?.id)]?.phase, .ready(.corrected))
    }

    @MainActor
    func testCheckingOffAndFailuresKeepTheFirstPlacement() async throws {
        let (chat, prefs) = try makeChat(verify: false)
        MarksProtocol.answer = Self.answer
        try await capture(chat)
        chat.prompt = "one"
        chat.submit()
        try await waitUntil { !chat.isStreaming }
        XCTAssertEqual(MarksProtocol.requests.count, 1, "No check when it's off")
        XCTAssertEqual(chat.screenAnnotations.entries[try XCTUnwrap(chat.messages.last?.id)]?.phase, .ready(.skipped))

        prefs.verifyScreenAnnotations = true
        MarksProtocol.failChecks = true
        try await capture(chat)
        chat.prompt = "two"
        chat.submit()
        try await waitUntil { !chat.isStreaming }
        let entry = try XCTUnwrap(chat.screenAnnotations.entries[try XCTUnwrap(chat.messages.last?.id)])
        guard case .ready(.unverified) = entry.phase else { return XCTFail("\(entry.phase)") }
        XCTAssertEqual(entry.marks.count, 1, "A failed check keeps the marks")
        if case .error = chat.generationState { XCTFail("A failed check doesn't fail the answer") }
    }

    @MainActor
    func testGuidanceNeedsTheSettingAndACapture() async throws {
        let (chat, prefs) = try makeChat()
        MarksProtocol.answer = "Plain."
        chat.removeScreen()
        chat.prompt = "no screen"
        chat.submit()
        try await waitUntil { !chat.isStreaming }
        XCTAssertFalse(MarksProtocol.requests[0].contains("kk-annotate"), "No capture, no guidance")

        prefs.screenAnnotationsEnabled = false
        try await capture(chat)
        chat.prompt = "off"
        chat.submit()
        try await waitUntil { !chat.isStreaming && MarksProtocol.requests.count == 2 }
        XCTAssertFalse(MarksProtocol.requests[1].contains("kk-annotate"), "Setting off, no guidance")
        XCTAssertFalse(KKCopy.systemPrompt(diagrams: true).contains("kk-annotate"))
        XCTAssertTrue(KKCopy.systemPrompt(diagrams: true, screenAnnotations: 2).contains("\"display\""), "Multiple captures explain display indices")
        XCTAssertFalse(KKCopy.systemPrompt(diagrams: true, screenAnnotations: 1).contains("captures are attached"))
    }

    @MainActor
    func testStopWhileCheckingKeepsMarksOffScreen() async throws {
        let (chat, _) = try makeChat()
        var shown = 0
        chat.screenAnnotations.onShow = { _ in shown += 1 }
        MarksProtocol.answer = Self.answer
        MarksProtocol.slowChecks = true
        try await capture(chat)
        chat.prompt = "where?"
        chat.submit()
        let id = try await { () async throws -> UUID in
            try await waitUntil { chat.messages.last.flatMap { chat.screenAnnotations.entries[$0.id] } != nil }
            return try XCTUnwrap(chat.messages.last?.id)
        }()
        XCTAssertEqual(chat.screenAnnotations.entries[id]?.phase, .checking(pass: 1))
        XCTAssertTrue(chat.isStreaming, "Stop stays available while checking")
        XCTAssertTrue(chat.messages.last?.isComplete == true, "The answer itself is complete")
        chat.stop()
        XCTAssertFalse(chat.isStreaming)
        guard case .ready(.unverified) = chat.screenAnnotations.entries[id]?.phase else { return XCTFail("Stopped checks are marked unchecked") }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(shown, 0, "Stopping doesn't put unchecked marks on screen")
    }
}

/// kk's window, the marks, and the drawing canvas working together.
final class ScreenAnnotationOverlayTests: XCTestCase {
    @MainActor
    func testMarksShowBelowKKWhichMovesAsideAndNoCanvasCoversThem() async throws {
        _ = NSApplication.shared
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        prefs.baseURL = "https://fixture.invalid/v1"
        prefs.onboardingComplete = true
        prefs.annotationsEnabled = true
        prefs.screenAnnotationsEnabled = true
        prefs.verifyScreenAnnotations = false
        prefs.alwaysOnTop = false
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MarksProtocol.self]
        MarksProtocol.reset()
        let context = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.9, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        let image = context.makeImage()!
        let snapshot = ScreenSnapshot(image: image, data: try ImageProcessor.jpegData(from: image))
        let app = AppState(preferences: prefs, keychain: TestKeychain(), apiClient: OpenAICompatibleClient(session: URLSession(configuration: config)),
                           captureService: ScreenCaptureService(permissionCheck: { true }, captureAttempt: { _ in snapshot }))
        app.togglePanel()
        defer { app.dismissPanel() }
        let panel = try XCTUnwrap(app.panelController.panel)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while app.chat.capturedDisplays.isEmpty || app.chat.currentPreviewData == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let display = try XCTUnwrap(app.chat.capturedDisplays.first)
        // Point at the middle of where kk's window is now.
        let local = panel.frame.offsetBy(dx: -display.frame.minX, dy: -display.frame.minY)
        let target = CGRect(x: local.midX - 40, y: local.midY - 20, width: 80, height: 40)
        let normalized = AIAnnotationGeometry.normalized(target, in: display.frame.size)
        MarksProtocol.answer = "It's here.\n\n```kk-annotate\n{\"annotations\": [{\"kind\": \"box\", \"rect\": [\(Int(normalized.minX)), \(Int(normalized.minY)), \(Int(normalized.maxX)), \(Int(normalized.maxY))], \"label\": \"Target\"}]}\n```"
        app.chat.prompt = "where?"
        app.chat.submit()
        while (app.chat.isStreaming || !app.screenMarks.isVisible), ContinuousClock.now < deadline.advanced(by: .seconds(5)) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(600))

        XCTAssertTrue(app.screenMarks.isVisible)
        let overlay = try XCTUnwrap(app.screenMarks.overlayPanels.first)
        XCTAssertTrue(overlay.ignoresMouseEvents, "Clicks reach what the marks point at")
        XCTAssertTrue(overlay.isVisible)
        XCTAssertEqual(overlay.frame, display.frame)
        XCTAssertGreaterThanOrEqual(panel.level.rawValue, overlay.level.rawValue, "kk stays above the marks")
        let order = NSWindow.windowNumbers(options: []) ?? []
        if let kkIndex = order.firstIndex(of: panel.windowNumber as NSNumber), let overlayIndex = order.firstIndex(of: overlay.windowNumber as NSNumber) {
            XCTAssertLessThan(kkIndex, overlayIndex, "kk is in front of the marks")
        }
        let global = AIAnnotationGeometry.screenRect(target, display: display.frame)
        XCTAssertFalse(panel.frame.intersects(global), "kk moved off the mark")
        XCTAssertFalse(app.chat.screenAnnotations.occluded)
        XCTAssertNil(app.annotations.canvasPanel, "No drawing canvas or frozen screen covers the marks")
        if let directory = ProcessInfo.processInfo.environment["KK_RENDER_DIR"], let view = overlay.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: directory).appendingPathComponent("marks-overlay.png"))
        }

        // Drawing hides the marks first.
        app.chat.onAnnotate?()
        XCTAssertFalse(app.screenMarks.isVisible)
        XCTAssertTrue(app.annotations.isActive)

        let captured = ContinuousClock.now.advanced(by: .seconds(5))
        while app.annotations.canvasPanel == nil || !app.chat.canSend, ContinuousClock.now < captured {
            app.chat.prompt = "next"
            try await Task.sleep(for: .milliseconds(20))
        }
        app.chat.screenAnnotations.show(try XCTUnwrap(app.chat.messages.last?.id))
        XCTAssertTrue(app.screenMarks.isVisible, "Show on Screen brings them back")
        let canvas = try XCTUnwrap(app.annotations.canvasPanel)
        XCTAssertGreaterThan(app.screenMarks.overlayPanels.first?.level.rawValue ?? 0, canvas.level.rawValue, "Over the frozen drawing canvas")
        XCTAssertGreaterThan(panel.level.rawValue, app.screenMarks.overlayPanels.first?.level.rawValue ?? .max, "Still below kk")
        let firstAnswer = try XCTUnwrap(app.chat.messages.last?.id)
        app.chat.prompt = "next"
        app.chat.submit()
        let sent = ContinuousClock.now.advanced(by: .seconds(5))
        while app.screenMarks.isVisible, ContinuousClock.now < sent { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(app.screenMarks.isVisible, "A new question clears the old marks")
        while app.chat.isStreaming, ContinuousClock.now < sent { try await Task.sleep(for: .milliseconds(20)) }
        app.chat.screenAnnotations.show(firstAnswer)
        XCTAssertTrue(app.screenMarks.isVisible, "Earlier answers' marks can be shown again")
        app.dismissPanel()
        XCTAssertFalse(app.screenMarks.isVisible, "Closing kk clears the marks")
        XCTAssertTrue(app.screenMarks.overlayPanels.isEmpty)
    }
}

private final class MarksProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var answer = "Plain answer."
    nonisolated(unsafe) static var checkReplies: [String] = []
    nonisolated(unsafe) static var failChecks = false
    nonisolated(unsafe) static var slowChecks = false
    nonisolated(unsafe) static var requests: [String] = []
    private static let lock = NSLock()
    private var cancelled = false

    static func reset() {
        lock.withLock { answer = "Plain answer."; checkReplies = []; failChecks = false; slowChecks = false; requests = [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = Self.body(of: request)
        let isCheck = body.contains("proposed marks")
        let (reply, fail, slow): (String, Bool, Bool) = Self.lock.withLock {
            Self.requests.append(body)
            guard isCheck else { return (Self.answer, false, false) }
            return (Self.checkReplies.isEmpty ? "OK" : Self.checkReplies.removeFirst(), Self.failChecks, Self.slowChecks)
        }
        let respond = { [self] in
            guard !self.cancelled else { return }
            if fail {
                let response = HTTPURLResponse(url: self.request.url!, statusCode: 500, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                self.client?.urlProtocol(self, didLoad: Data("{\"error\": {\"message\": \"overloaded\"}}".utf8))
                self.client?.urlProtocolDidFinishLoading(self)
                return
            }
            let chunk = try! JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": reply]]]])
            let stream = "data: \(String(decoding: chunk, as: UTF8.self))\n\ndata: [DONE]\n\n"
            let response = HTTPURLResponse(url: self.request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: Data(stream.utf8))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        if slow { DispatchQueue.global().asyncAfter(deadline: .now() + 3, execute: respond) } else { respond() }
    }
    override func stopLoading() { cancelled = true }

    private static func body(of request: URLRequest) -> String {
        if let data = request.httpBody { return String(decoding: data, as: UTF8.self) }
        guard let stream = request.httpBodyStream else { return "" }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

final class ScreenMarkStyleTests: XCTestCase {
    private typealias RGB = AIAnnotationColoring.RGB

    private func hueDistance(_ a: RGB, _ b: RGB) -> Double {
        let d = abs(a.hueSaturation.hue - b.hueSaturation.hue)
        return min(d, 360 - d)
    }

    func testDynamicColorKeepsRedUnlessItBlendsIn() {
        for background in [RGB(r: 1, g: 1, b: 1), RGB(r: 0.12, g: 0.12, b: 0.12), RGB(r: 0.15, g: 0.35, b: 0.75)] {
            let result = AIAnnotationColoring.shade(for: .red, chosen: false, on: background)
            XCTAssertEqual(result.color, .red, "\(background)")
            XCTAssertEqual(result.shade, RGB(.red), "Red stays untouched on \(background)")
        }
    }

    func testDynamicColorShiftsShadesWithinLimits() {
        for color in AIAnnotationColoring.palette {
            for background in [RGB(color), RGB(r: 0.45, g: 0.45, b: 0.45), RGB(r: 0.3, g: 0.08, b: 0.08), RGB(r: 1, g: 0.55, b: 0.4)] {
                let base = RGB(color)
                let result = AIAnnotationColoring.shade(for: color, chosen: true, on: background)
                XCTAssertEqual(result.color, color, "A chosen color is never swapped")
                XCTAssertLessThanOrEqual(hueDistance(result.shade, base), AIAnnotationColoring.maxHueShift + 0.5)
                XCTAssertLessThanOrEqual(abs(result.shade.hueSaturation.saturation - base.hueSaturation.saturation), AIAnnotationColoring.maxSaturationShift + 0.01)
                XCTAssertLessThanOrEqual(abs(result.shade.brightness - base.brightness), AIAnnotationColoring.maxBrightnessShift + 0.01)
                XCTAssertGreaterThanOrEqual(AIAnnotationColoring.distinctness(result.shade, on: background),
                                            AIAnnotationColoring.distinctness(base, on: background))
            }
        }
        // A red mark on a red error banner becomes a clearly different shade without leaving red.
        let banner = RGB(.red)
        let shifted = AIAnnotationColoring.shade(for: .red, chosen: true, on: banner).shade
        XCTAssertNotEqual(shifted, banner)
        XCTAssertGreaterThan(AIAnnotationColoring.distinctness(shifted, on: banner), AIAnnotationColoring.distinctness(banner, on: banner) + 0.15)
        // A light-green mark on white darkens to a green that reads.
        let green = AIAnnotationColoring.shade(for: .green, chosen: true, on: RGB(r: 1, g: 1, b: 1)).shade
        XCTAssertGreaterThanOrEqual(AIAnnotationColoring.distinctness(green, on: RGB(r: 1, g: 1, b: 1)), AIAnnotationColoring.threshold)
        XCTAssertLessThan(green.brightness, RGB(.green).brightness)
    }

    func testUncoloredMarksFallBackToBlueNotGreen() {
        let gray = RGB(r: 0.45, g: 0.45, b: 0.45)
        let banner = RGB(r: 0.85, g: 0.3, b: 0.35)
        for background in [gray, banner] {
            let result = AIAnnotationColoring.shade(for: .red, chosen: false, on: background)
            XCTAssertNotEqual(result.color, .green, "Never green, which reads as \"correct\"")
            XCTAssertTrue([.red, .blue].contains(result.color))
        }
        XCTAssertEqual(AIAnnotationColoring.alternate, .blue)
    }

    func testColorModesAndSampling() {
        let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
        // The left half is red, like an error banner.
        context.setFillColor(AnnotationColor.red.cgColor); context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let image = context.makeImage()!
        let onRed = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 150, y: 300, width: 200, height: 300)), color: .red)
        let greenOnWhite = AIAnnotation(id: "2", display: 0, shape: .point(CGPoint(x: 800, y: 500)), color: .green, colorChosen: true)
        let chosenRedOnRed = AIAnnotation(id: "3", display: 0, shape: .box(CGRect(x: 150, y: 300, width: 200, height: 300)), color: .red, colorChosen: true)
        let defaultRed = AIAnnotationColoring.apply(.red, to: [onRed, greenOnWhite, chosenRedOnRed], images: [0: image])
        XCTAssertNotEqual(defaultRed[0].paint, RGB(.red), "A mark on red changes shade")
        XCTAssertNotEqual(defaultRed[0].color, .green)
        XCTAssertEqual(defaultRed[1].color, .green, "The model's color is kept")
        XCTAssertLessThanOrEqual(hueDistance(defaultRed[1].paint, RGB(.green)), AIAnnotationColoring.maxHueShift + 0.5, "…as a shade of green")
        XCTAssertEqual(AIAnnotationColoring.apply(.red, to: [greenOnWhite.with(color: .blue)], images: [0: image])[0].paint, RGB(.blue),
                       "Untouched where it already stands out")
        XCTAssertEqual(defaultRed[2].color, .red, "A chosen red stays red")
        XCTAssertNotEqual(defaultRed[2].paint, RGB(.red), "…in a shade that stands out")

        let check = AIAnnotation(id: "4", display: 0, shape: .check(CGPoint(x: 800, y: 500)), color: .green)
        let cross = AIAnnotation(id: "5", display: 0, shape: .cross(CGPoint(x: 800, y: 500)), color: .red)
        let uncoloredBox = AIAnnotation(id: "6", display: 0, shape: .box(CGRect(x: 700, y: 300, width: 100, height: 100)), color: .red)
        let preferredBlue = AIAnnotationColoring.apply(.blue, to: [onRed, greenOnWhite, chosenRedOnRed, check, cross, uncoloredBox], images: [0: image])
        XCTAssertEqual(preferredBlue[0].color, .blue, "Uncolored marks use preferred color")
        XCTAssertEqual(preferredBlue[0].paint, RGB(.blue), "Blue stands out on red without shifting")
        XCTAssertEqual(preferredBlue[1].color, .green, "Model-chosen colors stay intact")
        XCTAssertEqual(preferredBlue[2].color, .red, "Model-chosen red stays red")
        XCTAssertNotEqual(preferredBlue[2].paint, RGB(.red), "…and still shifts shade for contrast")
        XCTAssertEqual(preferredBlue[3].color, .green, "Checkmarks keep their semantic green")
        XCTAssertEqual(preferredBlue[4].color, .red, "X marks keep their semantic red")
        XCTAssertEqual(preferredBlue[5].color, .blue, "Uncolored boxes take the preferred color")
        XCTAssertEqual(AIAnnotationColoring.apply(.purple, to: [onRed, check, cross], images: [:]).map(\.paint),
                       [RGB(.purple), RGB(.green), RGB(.red)], "Without a capture, preferred applies only to non-semantic marks")
    }

    func testModelColorNamesAndRoundTrip() {
        XCTAssertEqual(AIAnnotationParser.annotationColor(named: " Blue "), .blue)
        XCTAssertEqual(AIAnnotationParser.annotationColor(named: "teal"), .blue)
        XCTAssertEqual(AIAnnotationParser.annotationColor(named: "violet"), .purple)
        XCTAssertNil(AIAnnotationParser.annotationColor(named: "white"), "Only accent colors")
        let marks = [AIAnnotation(id: "1", display: 0, shape: .point(CGPoint(x: 10, y: 10)), color: .red, colorChosen: true),
                     AIAnnotation(id: "2", display: 0, shape: .point(CGPoint(x: 20, y: 20)), color: .red)]
        let parsed = AIAnnotationParser.parse(AIAnnotationParser.json(for: marks))
        XCTAssertEqual(parsed?.map(\.colorChosen), [true, false])
        XCTAssertTrue(KKCopy.screenAnnotationGuidance(displays: 1).contains("\"color\""))
        XCTAssertTrue(KKCopy.screenAnnotationGuidance(displays: 1, preferredColor: .purple).contains("preferred color (purple)"))
    }

    func testPreferredBlueShiftsOnBlueBackground() {
        let context = CGContext(data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(AnnotationColor.blue.cgColor); context.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        let blueImage = context.makeImage()!
        let box = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 200, y: 200, width: 300, height: 300)), color: .red)
        let styled = AIAnnotationColoring.apply(.blue, to: [box], images: [0: blueImage])
        XCTAssertNotEqual(styled[0].paint, RGB(.blue), "Preferred blue still shifts for contrast on a blue background")
        XCTAssertNotEqual(styled[0].color, .green, "Never falls back to green")
    }

    func testTextSizeAndLineWeightChangeTheDrawing() {
        let mark = AIAnnotation(id: "1", display: 0, shape: .box(CGRect(x: 400, y: 400, width: 100, height: 100)), color: .red, label: "Settings")
        let size = CGSize(width: 1000, height: 800)
        let small = AIAnnotationRenderer.layout([mark], size: size, style: .init(markStyle: ScreenMarkStyle(textScale: 0.8)))
        let large = AIAnnotationRenderer.layout([mark], size: size, style: .init(markStyle: ScreenMarkStyle(textScale: 1.6)))
        XCTAssertGreaterThan(large.labels["1"]!.width, small.labels["1"]!.width * 1.6)
        XCTAssertGreaterThan(large.labels["1"]!.height, small.labels["1"]!.height * 1.6)

        func inkedPixels(_ lineWidth: CGFloat) -> Int {
            let context = CGContext(data: nil, width: 1000, height: 800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            AIAnnotationRenderer.draw([AIAnnotation(id: "1", display: 0, shape: .ellipse(CGRect(x: 300, y: 300, width: 300, height: 300)), color: .red)],
                                      in: context, size: size, style: .init(markStyle: ScreenMarkStyle(lineWidth: lineWidth)))
            let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
            var count = 0
            for y in stride(from: 0, to: 800, by: 2) { for x in stride(from: 0, to: 1000, by: 2) where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.6 { count += 1 } }
            return count
        }
        XCTAssertGreaterThan(inkedPixels(7), inkedPixels(2) * 2, "Heavier lines draw more ink")
    }

    @MainActor
    func testPreferencesClampResetAndReachTheStore() throws {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let prefs = Preferences(defaults: suite)
        XCTAssertEqual(prefs.screenMarkColor, .red, "Red by default")
        suite.set("dynamic", forKey: "screenMarkColor")
        XCTAssertEqual(Preferences(defaults: suite).screenMarkColor, .red, "Legacy dynamic migrates to red")
        prefs.screenMarkTextScale = 9
        XCTAssertEqual(prefs.screenMarkTextScale, ScreenMarkStyle.textScales.upperBound)
        prefs.screenMarkLineWidth = 0
        XCTAssertEqual(prefs.screenMarkLineWidth, ScreenMarkStyle.lineWidths.lowerBound)
        let chat = ChatController(preferences: prefs, keychain: TestKeychain(), captureService: ScreenCaptureService(permissionCheck: { false }), apiClient: OpenAICompatibleClient())
        prefs.screenMarkColor = .purple
        prefs.screenMarkLineWidth = 5
        XCTAssertEqual(chat.screenAnnotations.markStyle, ScreenMarkStyle(color: .purple, textScale: 2, lineWidth: 5))
        prefs.resetAdvanced()
        XCTAssertEqual(chat.screenAnnotations.markStyle, ScreenMarkStyle())
        XCTAssertFalse(prefs.showStaleMarksOnOriginalScreenshot)
    }

    @MainActor
    func testStaleOverlayPreferenceAndHoverGating() throws {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let prefs = Preferences(defaults: suite)
        XCTAssertFalse(prefs.showStaleMarksOnOriginalScreenshot, "Off by default")
        prefs.showStaleMarksOnOriginalScreenshot = true
        XCTAssertTrue(Preferences(defaults: suite).showStaleMarksOnOriginalScreenshot, "Persists")

        let chat = ChatController(preferences: prefs, keychain: TestKeychain(), captureService: ScreenCaptureService(permissionCheck: { false }), apiClient: OpenAICompatibleClient())
        let store = chat.screenAnnotations
        XCTAssertTrue(store.showStaleMarksOnOriginalScreenshot)

        let controller = AIAnnotationController(store: store, panelController: nil)
        let msgID = UUID()
        let context = CGContext(data: nil, width: 200, height: 150, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 200, height: 150))
        let imgData = try ImageProcessor.jpegData(from: context.makeImage()!)
        let mark = AIAnnotation(id: "m1", display: 0, shape: .box(CGRect(x: 100, y: 100, width: 200, height: 200)), color: .red, label: "Save")
        let display = CapturedDisplay(displayID: nil, frame: CGRect(x: 0, y: 0, width: 200, height: 150), name: "Test")
        store.register(.init(messageID: msgID, marks: [mark], displays: [display], images: [imgData], phase: .ready(.verified), codes: []))

        // Not stale yet: hovering card does not show stale screenshot overlay.
        store.setCardHover(msgID, hovering: true)
        XCTAssertFalse(controller.isStaleOverlayVisible)
        store.setCardHover(msgID, hovering: false)

        // Once stale with toggle on, hovering card shows overlay with all marks.
        store.markStale(msgID)
        store.setCardHover(msgID, hovering: true)
        XCTAssertTrue(controller.isStaleOverlayVisible)
        XCTAssertEqual(store.activeStalePreview?.messageID, msgID)
        XCTAssertEqual(store.activeStalePreview?.highlighted, [])
        let stalePanel = try XCTUnwrap(controller.staleOverlayPanels.first)
        XCTAssertTrue(stalePanel.ignoresMouseEvents)
        XCTAssertEqual(stalePanel.sharingType, NSWindow.SharingType.none)

        // Exiting card clears overlay.
        store.setCardHover(msgID, hovering: false)
        XCTAssertFalse(controller.isStaleOverlayVisible)

        // Hovering inline underline on stale message overlays original screenshot highlighting that mark.
        store.setLinkHover(.init(messageID: msgID, linkKey: "k1", markIDs: ["m1"], sourceRect: CGRect(x: 10, y: 10, width: 40, height: 14)))
        XCTAssertTrue(controller.isStaleOverlayVisible)
        XCTAssertEqual(store.activeStalePreview?.highlighted, ["m1"])
        XCTAssertTrue(store.isHighlighted("m1"))

        // Turning off the setting hides the overlay immediately.
        prefs.showStaleMarksOnOriginalScreenshot = false
        XCTAssertFalse(controller.isStaleOverlayVisible)
        XCTAssertNil(store.activeStalePreview)
        store.clearLinkHover(linkKey: "k1")

        // Turning it back on and hovering a chip highlights that mark on the stale screenshot.
        prefs.showStaleMarksOnOriginalScreenshot = true
        store.highlight("m1", messageID: msgID)
        XCTAssertTrue(controller.isStaleOverlayVisible)
        XCTAssertEqual(store.activeStalePreview?.highlighted, ["m1"])

        // Hiding while hovering a stale card must NOT recreate the stale screenshot overlay.
        store.setCardHover(msgID, hovering: true)
        store.hide()
        XCTAssertFalse(controller.isStaleOverlayVisible, "hide() must clear card hover rather than recreating the stale overlay")
        XCTAssertNil(store.hoveredCardMessageID)

        // Reset clears stale state and overlays.
        store.reset()
        XCTAssertFalse(controller.isStaleOverlayVisible)
        XCTAssertFalse(store.isStale(msgID))
        prefs.resetAdvanced()
        XCTAssertFalse(prefs.showStaleMarksOnOriginalScreenshot)
    }

    @MainActor
    func testOrphanedMarksAreMarkedStaleWhenOtherMarksDisplay() throws {
        let suite = UserDefaults(suiteName: UUID().uuidString)!
        let prefs = Preferences(defaults: suite)
        prefs.showStaleMarksOnOriginalScreenshot = true
        let store = AIAnnotationStore()
        store.showStaleMarksOnOriginalScreenshot = true
        let controller = AIAnnotationController(store: store, panelController: nil)
        let screen = try XCTUnwrap(NSScreen.main)
        let display = CapturedDisplay(screen: screen)
        let msgID = UUID()
        let context = CGContext(data: nil, width: 100, height: 80, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 100, height: 80))
        let imgData = try ImageProcessor.jpegData(from: context.makeImage()!)
        let visibleMark = AIAnnotation(id: "v1", display: 0, shape: .point(CGPoint(x: 500, y: 500)), color: .red)
        let orphanMark = AIAnnotation(id: "o1", display: 2, shape: .point(CGPoint(x: 200, y: 200)), color: .blue)
        store.register(.init(messageID: msgID, marks: [visibleMark, orphanMark], displays: [display], images: [imgData], phase: .ready(.verified), codes: []))

        controller.show(msgID)
        defer { controller.hide() }
        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(store.isStale(msgID), "Orphaned marks should mark the entry stale even when other marks display")
    }
}

private extension AIAnnotation {
    func with(color: AnnotationColor) -> AIAnnotation { var mark = self; mark.color = color; return mark }
}
