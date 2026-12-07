import AppKit
import Carbon.HIToolbox
import XCTest
@testable import kk

final class EarlyTypingTests: XCTestCase {
    @MainActor
    private func key(_ characters: String, code: Int = kVK_ANSI_A, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code))!
    }

    @MainActor
    func testKeysBeforeThePromptIsReadyArePrependedOnceItFocuses() async throws {
        let panel = KKPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let buffer = EarlyTypingBuffer()
        buffer.typingIsBufferable = { true }
        panel.onPromptFocus = { buffer.promptDidFocus() }
        buffer.begin(for: panel)
        defer { buffer.end() }

        XCTAssertNil(buffer.handle(key("h", window: panel)))
        XCTAssertNil(buffer.handle(key("x", window: panel)))
        XCTAssertNil(buffer.handle(key("\u{7F}", code: kVK_Delete, window: panel)), "Delete removes a kept key")
        XCTAssertNil(buffer.handle(key("i", window: panel)))
        XCTAssertNil(buffer.handle(key(" ", code: kVK_Space, window: panel)))
        XCTAssertNotNil(buffer.handle(key("c", modifiers: .command, window: panel)), "Shortcuts pass through")
        XCTAssertNotNil(buffer.handle(key("∂", modifiers: .option, window: panel)), "Option shortcuts pass through")
        XCTAssertNotNil(buffer.handle(key("\r", code: kVK_Return, window: panel)), "Return isn't kept")
        XCTAssertNotNil(buffer.handle(key("\u{1B}", code: kVK_Escape, window: panel)), "Escape still dismisses")
        XCTAssertEqual(buffer.text, "hi ")

        // The question field arrives with text already in it, then takes focus.
        let content = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        panel.contentView = content
        let prompt = PromptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        content.addSubview(prompt)
        prompt.string = "there"
        panel.promptEditor = prompt
        XCTAssertTrue(panel.makeFirstResponder(prompt))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(prompt.string, "hi there")
        XCTAssertEqual(prompt.selectedRange().location, 8, "The caret ends after everything typed")
        XCTAssertEqual(buffer.text, "")
        XCTAssertFalse(buffer.isActive, "Buffering stops once the field has focus")
    }

    @MainActor
    func testOtherTextFieldsAndInputMethodsAreLeftAlone() {
        let panel = KKPanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        let other = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 20))
        panel.contentView = NSView(frame: panel.contentRect(forFrameRect: panel.frame))
        panel.contentView?.addSubview(other)
        let buffer = EarlyTypingBuffer()
        buffer.typingIsBufferable = { true }
        buffer.begin(for: panel)
        defer { buffer.end() }
        panel.makeFirstResponder(other)
        XCTAssertNotNil(buffer.handle(key("a", window: panel)), "A focused text field keeps its own keys")
        panel.makeFirstResponder(nil)
        buffer.typingIsBufferable = { false }
        XCTAssertNotNil(buffer.handle(key("a", window: panel)), "Input methods compose in the field instead")
        let elsewhere = NSWindow(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: false)
        elsewhere.isReleasedWhenClosed = false
        buffer.typingIsBufferable = { true }
        XCTAssertNotNil(buffer.handle(key("a", window: elsewhere)), "Other kk windows keep their keys")
        XCTAssertEqual(buffer.text, "")
        buffer.end()
        XCTAssertFalse(buffer.isActive)
    }
}
