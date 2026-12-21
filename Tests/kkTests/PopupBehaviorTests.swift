import AppKit
import SwiftUI
import XCTest
@testable import kk

final class PopupBehaviorTests: XCTestCase {
    @MainActor
    private func app() -> AppState {
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        prefs.onboardingComplete = true
        prefs.annotationsEnabled = false
        return AppState(preferences: prefs, keychain: TestKeychain(), captureService: ScreenCaptureService(permissionCheck: { false }))
    }

    @MainActor
    func testOutsideClickDismissesShortDraftsEvenWithSettingsVisible() {
        let state = app()
        state.openSettings()
        defer { state.settingsWindow?.close(); state.dismissPanel() }
        for prompt in ["", "a", "ab", "abc"] {
            state.togglePanel()
            state.chat.prompt = prompt
            XCTAssertTrue(state.panelController.isVisible)
            state.dismissEmptyPopupOnOutsideClick(at: NSPoint(x: -50000, y: -50000))
            XCTAssertEqual(state.panelController.isVisible, prompt.count > 2)
            if state.panelController.isVisible { state.dismissPanel() }
        }
    }

    @MainActor
    func testDeactivationFallbackDismissesOnlyShortDrafts() {
        let state = app()
        state.togglePanel()
        state.chat.prompt = "ab"
        state.dismissShortDraftAfterDeactivation()
        XCTAssertFalse(state.panelController.isVisible)
        state.togglePanel()
        state.chat.prompt = "Keep this"
        state.dismissShortDraftAfterDeactivation()
        XCTAssertTrue(state.panelController.isVisible)
        state.dismissPanel()
    }

    @MainActor
    func testSettingsDockAndUnfocusedWindowDoesNotAcquireFocusOnDismiss() async throws {
        let state = app()
        state.openSettings()
        let settings = try XCTUnwrap(state.settingsWindow)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        settings.resignKey()
        state.togglePanel()
        state.dismissPanel()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(settings.isKeyWindow)
        XCTAssertTrue(settings.isVisible)
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        settings.close()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
    }

    @MainActor
    func testThresholdAndPalettePreferencesPersist() {
        let suite = "kk-palette-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertEqual(prefs.discardSensitivityLevel, 1)
        prefs.discardSensitivityLevel = 3
        prefs.palettePosition = .popup
        let restored = Preferences(defaults: defaults)
        XCTAssertEqual(restored.discardSensitivityLevel, 3)
        XCTAssertEqual(restored.palettePosition, .popup)
        let doc = AnnotationDocument()
        doc.begin(at: .zero, tool: .freehand, color: .red, lineWidth: 3)
        doc.move(to: CGPoint(x: 200, y: 0)); doc.finish()
        XCTAssertTrue(doc.requiresDiscardConfirmation(strokeThreshold: 160))
        XCTAssertFalse(doc.requiresDiscardConfirmation(strokeThreshold: 400))
    }

    func testPaletteEdgesAndPopupAboveBelowRemainOnScreen() {
        let visible = CGRect(x: -1800, y: 40, width: 1800, height: 1000)
        let size = CGSize(width: 480, height: 76)
        for position in PalettePosition.allCases {
            XCTAssertTrue(visible.contains(position.frame(in: visible, size: size, popup: CGRect(x: -1200, y: 600, width: 680, height: 120))))
        }
        let high = CGRect(x: -1200, y: 600, width: 680, height: 120)
        XCTAssertEqual(PalettePosition.popup.frame(in: visible, size: size, popup: high).maxY, high.minY - 12)
        let low = CGRect(x: -1200, y: 50, width: 680, height: 120)
        XCTAssertEqual(PalettePosition.popup.frame(in: visible, size: size, popup: low).minY, low.maxY + 12)
    }

    @MainActor
    func testEscapeDismissesSingleTurnPopupRegardlessOfFocusedView() async throws {
        _ = NSApplication.shared
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EscapeFixtureProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        func makeSingleTurnApp(clipboard: ClipboardWriting = SystemClipboardWriter()) async throws -> (AppState, KKPanel) {
            let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            prefs.baseURL = "https://fixture.invalid/v1"
            prefs.onboardingComplete = true
            prefs.annotationsEnabled = false
            let app = AppState(preferences: prefs, keychain: TestKeychain(), clipboard: clipboard, apiClient: OpenAICompatibleClient(session: session), captureService: ScreenCaptureService(permissionCheck: { false }))
            app.togglePanel()
            app.chat.prompt = "Explain this"
            app.chat.submit()
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while (app.chat.isStreaming || app.panelController.panel?.promptEditor == nil) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try await Task.sleep(for: .milliseconds(150))
            let panel = try XCTUnwrap(app.panelController.panel)
            panel.contentView?.layoutSubtreeIfNeeded()
            return (app, panel)
        }

        func escapeEvent(for panel: KKPanel, modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        }

        // 1. Focus on panel itself (e.g. clicking non-text popup background/header)
        do {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(panel.firstResponder === panel)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertFalse(app.panelController.isVisible, "Escape with panel as firstResponder should close popup")
        }

        // 2. Modified Escape (⌘Escape, ⌥Escape, ⌃Escape, ⇧Escape) does not close popup
        for modifier in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(panel.firstResponder === panel)
            panel.sendEvent(try escapeEvent(for: panel, modifiers: modifier))
            XCTAssertTrue(app.panelController.isVisible, "Escape with modifier \(modifier.rawValue) should not dismiss popup")
        }

        // 3. Focus on a non-text focusable NSView inside KKPanel
        do {
            var dismissed = false
            let panel = KKPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.onEscape = { dismissed = true }
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            let focusable = FocusableTestView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
            container.addSubview(focusable)
            panel.contentView = container
            panel.orderFrontRegardless()
            defer { panel.close() }
            XCTAssertTrue(panel.makeFirstResponder(focusable))
            XCTAssertTrue(panel.firstResponder === focusable)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertTrue(dismissed, "Escape with a non-text view focused should bubble to KKPanel and close popup")
        }

        // 4. Focus on a non-editable NSTextView (e.g. selectable response text)
        do {
            var dismissed = false
            let panel = KKPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.onEscape = { dismissed = true }
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            let readOnlyText = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
            readOnlyText.isEditable = false
            readOnlyText.isSelectable = true
            readOnlyText.string = "Selectable answer text"
            container.addSubview(readOnlyText)
            panel.contentView = container
            panel.orderFrontRegardless()
            defer { panel.close() }
            XCTAssertTrue(panel.makeFirstResponder(readOnlyText))
            XCTAssertTrue(panel.firstResponder === readOnlyText)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertTrue(dismissed, "Escape with a non-editable selectable text view focused should close popup")
        }

        // 5. Escape cancels inline prompt editing without closing popup even when panel has focus
        do {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            let responseID = try XCTUnwrap(app.chat.messages.last(where: { $0.role == .assistant })?.id)
            app.chat.beginEditing(responseID: responseID)
            XCTAssertNotNil(app.chat.editingMessageID)
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(panel.firstResponder === panel)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertNil(app.chat.editingMessageID, "Escape should cancel inline editing")
            XCTAssertTrue(app.panelController.isVisible, "Cancelling inline edit should keep popup open")
        }

        // 6. Escape closes screen preview popover without closing popup when panel has focus
        do {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            app.chat.isPreviewPresented = true
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(panel.firstResponder === panel)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertFalse(app.chat.isPreviewPresented, "Escape should close screen preview")
            XCTAssertTrue(app.panelController.isVisible, "Closing preview should keep popup open")
        }

        // 7. Escape on multi-turn chat respects confirmDismissChat when panel has focus
        do {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            app.preferences.confirmDismissChat = true
            app.chat.prompt = "Follow up"
            app.chat.submit()
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while (app.chat.isStreaming || !app.chat.isMultiTurn) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            var confirmations = 0
            app.confirmChatDismissal = { confirmations += 1; return false }
            XCTAssertTrue(panel.makeFirstResponder(nil))
            XCTAssertTrue(panel.firstResponder === panel)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertEqual(confirmations, 1)
            XCTAssertTrue(app.panelController.isVisible, "Declining multi-turn confirmation should keep popup open")
            app.confirmChatDismissal = { confirmations += 1; return true }
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertEqual(confirmations, 2)
            XCTAssertFalse(app.panelController.isVisible, "Confirming multi-turn dismissal should close popup")
        }

        // 8. Focus on prompt bar with marked text should NOT dismiss popup
        do {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            let editor = try XCTUnwrap(panel.promptEditor)
            XCTAssertTrue(panel.makeFirstResponder(editor))
            XCTAssertTrue(panel.firstResponder === editor)
            editor.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
            XCTAssertTrue(editor.hasMarkedText())
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertTrue(app.panelController.isVisible, "Escape should not dismiss while composing marked text")
        }

        // 9. Focus on prompt bar without marked text still dismisses popup
        do {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            let editor = try XCTUnwrap(panel.promptEditor)
            XCTAssertTrue(panel.makeFirstResponder(editor))
            XCTAssertTrue(panel.firstResponder === editor)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertFalse(app.panelController.isVisible, "Escape in prompt editor should close popup")
        }

        // 10. Focus on interactive widget web view still returns focus to prompt rather than closing
        do {
            var dismissed = false
            let panel = KKPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.onEscape = { dismissed = true }
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
            let editor = PromptTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
            editor.isEditable = true
            let widget = WidgetWebView(frame: NSRect(x: 0, y: 30, width: 100, height: 100))
            container.addSubview(editor)
            container.addSubview(widget)
            panel.contentView = container
            panel.promptEditor = editor
            panel.orderFrontRegardless()
            defer { panel.close() }
            XCTAssertTrue(panel.makeFirstResponder(widget))
            XCTAssertTrue(panel.firstResponder === widget)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertFalse(dismissed, "Escape in a widget should focus the prompt instead of closing kk")
            XCTAssertTrue(panel.firstResponder === editor)
        }

        // 11. Focus on a view that swallows keyDown (e.g. SwiftUI/Markdown/scroll/diagram host) still dismisses popup
        do {
            let (app, panel) = try await makeSingleTurnApp()
            defer { app.dismissPanel() }
            let swallower = EscapeSwallowingTestView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
            panel.contentView?.addSubview(swallower)
            XCTAssertTrue(panel.makeFirstResponder(swallower))
            XCTAssertTrue(panel.firstResponder === swallower)
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertFalse(app.panelController.isVisible, "Escape must close popup even when the focused view swallows keyDown")
        }

        // 12. Multi-turn Escape from a non-prompt view that swallows keyDown still runs confirmDismissChat and copyChatOnDismiss
        do {
            let clipboard = EscapeFixtureClipboard()
            let (app, panel) = try await makeSingleTurnApp(clipboard: clipboard)
            defer { app.dismissPanel(); app.copyFeedback.hide() }
            app.preferences.confirmDismissChat = true
            app.preferences.copyChatOnDismiss = true
            app.chat.prompt = "Follow up"
            app.chat.submit()
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            while (app.chat.isStreaming || !app.chat.isMultiTurn) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            var confirmations = 0
            app.confirmChatDismissal = { confirmations += 1; return false }
            let swallower = EscapeSwallowingTestView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
            panel.contentView?.addSubview(swallower)
            XCTAssertTrue(panel.makeFirstResponder(swallower))
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertEqual(confirmations, 1)
            XCTAssertNil(clipboard.text)
            XCTAssertTrue(app.panelController.isVisible)

            app.confirmChatDismissal = { confirmations += 1; return true }
            panel.sendEvent(try escapeEvent(for: panel))
            XCTAssertEqual(confirmations, 2)
            XCTAssertTrue(clipboard.text?.contains("## You\n\nExplain this") == true, "Multi-turn Escape must copy transcript when copyChatOnDismiss is enabled")
            XCTAssertFalse(app.panelController.isVisible)
        }
    }
}

@MainActor
private final class EscapeFixtureClipboard: ClipboardWriting {
    var text: String?
    func write(_ text: String) -> Bool {
        self.text = text
        return true
    }
}

private final class FocusableTestView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private final class EscapeSwallowingTestView: NSView {
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
        // Intentionally swallow Escape without forwarding to super.
    }
    override func cancelOperation(_ sender: Any?) {
        // Intentionally ignore cancelOperation.
    }
}

private final class EscapeFixtureProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let body = "data: {\"choices\":[{\"delta\":{\"content\":\"Single-turn answer.\"}}]}\n\ndata: [DONE]\n\n"
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class ManualResizeMinimumTests: XCTestCase {
    @MainActor
    func testManualResizeNeverShrinksBelowUsableSize() async throws {
        _ = NSApplication.shared
        for blankSpace in [false, true] {
            let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            prefs.placeInBlankSpace = blankSpace
            let controller = PanelController(preferences: prefs, placementCapture: { _ in throw KKError.screenCapturePermission })
            let screen = try XCTUnwrap(NSScreen.main)
            controller.show(rootView: AnyView(Color.clear), on: screen)
            defer { controller.hide() }
            let panel = try XCTUnwrap(controller.panel)
            let expectedWidth = blankSpace ? min(PanelController.minimumWidth, prefs.openingWidth) : prefs.openingWidth

            // Before sending: the launcher's own height.
            controller.updateLayout(hasResponse: false, minimumHeight: 121)
            let launcher = controller.windowWillResize(panel, to: NSSize(width: 100, height: 30))
            XCTAssertEqual(launcher.width, expectedWidth)
            XCTAssertEqual(launcher.height, 121)

            // After an answer: at least the chat minimum, even if the content reports less.
            controller.updateLayout(hasResponse: true, minimumHeight: 150, contentHeight: 400, preferredWidth: 680)
            try await Task.sleep(for: .milliseconds(400))
            let chat = controller.windowWillResize(panel, to: NSSize(width: 100, height: 30))
            XCTAssertEqual(chat.width, expectedWidth)
            XCTAssertEqual(chat.height, PanelController.minimumChatHeight)

            // Larger sizes pass through unchanged.
            XCTAssertEqual(controller.windowWillResize(panel, to: NSSize(width: 700, height: 500)), NSSize(width: 700, height: 500))
        }
    }
}
