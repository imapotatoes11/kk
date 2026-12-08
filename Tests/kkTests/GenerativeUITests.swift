import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import kk

final class GenerativeUITests: XCTestCase {
    func testDocumentLocksDownTheWidget() {
        let theme = GenerativeUI.Theme(isDark: true, accent: nil, textSize: 15)
        let page = GenerativeUI.document("<!DOCTYPE html><button>Go</button>", theme: theme)
        XCTAssertTrue(page.contains("default-src 'none'"))
        XCTAssertTrue(page.contains("connect-src 'none'"))
        XCTAssertTrue(page.contains("form-action 'none'"))
        XCTAssertLessThan(page.range(of: "Content-Security-Policy")!.lowerBound, page.range(of: "<button>")!.lowerBound,
                          "The policy comes before any widget markup")
        XCTAssertFalse(page.lowercased().contains("<!doctype html><button>"), "A model's doctype is dropped")
        XCTAssertTrue(page.contains("--kk-text: #F5F5F7"), "Dark theme variables")
        XCTAssertTrue(page.contains("--kk-font-size: 15px"))
        XCTAssertNotEqual(theme.css, GenerativeUI.Theme(isDark: false, accent: nil, textSize: 15).css)
    }

    func testEventsAreValidated() {
        XCTAssertEqual(GenerativeUI.Event(["type": "height", "value": 240]), .height(240))
        XCTAssertNil(GenerativeUI.Event(["type": "height", "value": -1]))
        XCTAssertNil(GenerativeUI.Event(["type": "height", "value": "tall"]))
        XCTAssertEqual(GenerativeUI.Event(["type": "height", "value": 1e9]), .height(100_000))
        XCTAssertEqual(GenerativeUI.Event(["type": "error", "message": String(repeating: "x", count: 900)]), .error(String(repeating: "x", count: 500)))
        XCTAssertEqual(GenerativeUI.Event(["type": "scrollable", "value": true]), .scrollable(true))
        XCTAssertNil(GenerativeUI.Event(["type": "navigate", "url": "https://example.com"]))
        XCTAssertNil(GenerativeUI.Event("height"))
        XCTAssertEqual(GenerativeUI.frameHeight(for: 5), GenerativeUI.minimumHeight)
        XCTAssertEqual(GenerativeUI.frameHeight(for: 5000), GenerativeUI.maximumInlineHeight)
    }

    func testGuidanceOnlyWhenEnabled() {
        XCTAssertFalse(KKCopy.systemPrompt(diagrams: true).contains("kk-ui"))
        let prompt = KKCopy.systemPrompt(diagrams: true, generativeUI: true, customInstructions: "Be brief.")
        XCTAssertTrue(prompt.contains("```kk-ui"))
        XCTAssertTrue(prompt.hasSuffix("</user_instructions>"), "Custom instructions stay last")
    }

    @MainActor
    func testRegistryPausesTheOldestWidgets() {
        let registry = GenerativeUIRegistry()
        let ids = (0..<(GenerativeUI.liveLimit + 2)).map { _ in UUID() }
        ids.forEach(registry.activate)
        XCTAssertFalse(registry.isLive(ids[0]))
        XCTAssertFalse(registry.isLive(ids[1]))
        XCTAssertTrue(registry.isLive(ids.last!))
        registry.activate(ids[0])
        XCTAssertTrue(registry.isLive(ids[0]), "Running a paused widget pauses another")
        XCTAssertFalse(registry.isLive(ids[2]))
    }

    /// A widget runs, reports its size and errors, can't reach the network, and keeps its
    /// state when the appearance changes.
    @MainActor
    func testWidgetRunsSandboxedAndRestylesInPlace() async throws {
        _ = NSApplication.shared
        let html = """
        <div id="box" style="height: 180px; color: var(--kk-text)">Widget</div>
        <script>
          let count = 0; window.bump = () => ++count;
          fetch('https://example.com/leak').then(() => { document.body.dataset.network = 'reached'; })
            .catch(() => { document.body.dataset.network = 'blocked'; });
          const image = new Image(); image.src = 'https://example.com/pixel.png';
          setTimeout(() => { throw new Error('boom'); }, 50);
        </script>
        """
        let model = WidgetHarness.Model(theme: GenerativeUI.Theme(isDark: false, accent: nil, textSize: 14))
        let host = NSHostingView(rootView: WidgetHarness(model: model, html: html))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while (model.height == nil || model.errors.isEmpty), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertGreaterThanOrEqual(model.height ?? 0, 180, "The widget reports its content height")
        XCTAssertTrue(model.errors.contains { $0.contains("boom") }, "Script errors are reported")

        func all(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(all) }
        let web = try XCTUnwrap(all(host).compactMap { $0 as? WidgetWebView }.first)
        var network: String?
        while network == nil, ContinuousClock.now < deadline {
            network = try? await web.evaluateJavaScript("document.body.dataset.network") as? String
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(network, "blocked", "The content security policy blocks network requests")
        let rtc = try await web.evaluateJavaScript("typeof RTCPeerConnection") as? String
        XCTAssertEqual(rtc, "undefined", "No peer connections")

        let first = try await web.evaluateJavaScript("bump()") as? Int
        XCTAssertEqual(first, 1)
        model.theme = GenerativeUI.Theme(isDark: true, accent: nil, textSize: 14)
        try await Task.sleep(for: .milliseconds(400))
        let second = try await web.evaluateJavaScript("bump()") as? Int
        XCTAssertEqual(second, 2, "Changing appearance doesn't reload the widget")
        let text = try await web.evaluateJavaScript("getComputedStyle(document.documentElement).getPropertyValue('--kk-text').trim()") as? String
        XCTAssertEqual(text, "#F5F5F7", "The widget picks up dark colors")
    }
}

private struct WidgetHarness: View {
    @MainActor final class Model: ObservableObject {
        @Published var theme: GenerativeUI.Theme
        var height: CGFloat?
        var errors: [String] = []
        init(theme: GenerativeUI.Theme) { self.theme = theme }
    }

    @ObservedObject var model: Model
    let html: String

    var body: some View {
        InteractiveWidgetView(html: html, theme: model.theme, reloadToken: 0, onEvent: { event in
            switch event {
            case .height(let value): model.height = value
            case .error(let message): model.errors.append(message)
            default: break
            }
        }, onTerminate: {})
        .frame(width: 400, height: 300)
    }
}
