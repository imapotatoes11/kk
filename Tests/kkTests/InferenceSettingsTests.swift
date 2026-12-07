import AppKit
import SwiftUI
import XCTest
@testable import kk

final class InferenceSettingsTests: XCTestCase {
    func testCustomInstructionsAreAppendedToTheSystemPrompt() {
        let base = KKCopy.systemPrompt(diagrams: true)
        XCTAssertEqual(KKCopy.systemPrompt(diagrams: true, customInstructions: "  \n "), base, "Blank instructions change nothing")
        let prompt = KKCopy.systemPrompt(diagrams: false, customInstructions: "  Reply in French.\n")
        XCTAssertTrue(prompt.hasPrefix(KKCopy.systemPrompt(diagrams: false)))
        XCTAssertTrue(prompt.contains(KKCopy.customInstructionsPreamble))
        XCTAssertTrue(prompt.hasSuffix("<user_instructions>\nReply in French.\n</user_instructions>"))
    }

    func testEditsStopAtTheLimit() {
        let limit = 10
        XCTAssertEqual(Preferences.limitedEdit(from: "", to: "short", limit: limit), "short")
        XCTAssertEqual(Preferences.limitedEdit(from: "", to: "a long paste here", limit: limit), "a long pas", "A paste is cut to the limit")
        XCTAssertEqual(Preferences.limitedEdit(from: "0123456789", to: "0123456789x", limit: limit), "0123456789")
        XCTAssertEqual(Preferences.limitedEdit(from: "", to: "a long paste here", limit: nil), "a long paste here", "No limit when turned off")
        // Text saved with the limit off is never cut, and can only shrink.
        XCTAssertEqual(Preferences.limitedEdit(from: "0123456789AB", to: "0123456789ABC", limit: limit), "0123456789AB")
        XCTAssertEqual(Preferences.limitedEdit(from: "0123456789AB", to: "0123456789A", limit: limit), "0123456789A")
    }

    @MainActor
    func testTurningTheLimitBackOnKeepsLongInstructions() {
        let limit = KKCopy.customInstructionsLimit
        let long = String(repeating: "a", count: limit) + "OVERFLOW"
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertFalse(prefs.unlimitedCustomInstructions, "The limit is on by default")
        XCTAssertEqual(prefs.customInstructionsLimit, limit)
        prefs.unlimitedCustomInstructions = true
        prefs.customInstructions = long
        XCTAssertNil(prefs.customInstructionsLimit)
        XCTAssertFalse(prefs.customInstructionsOverLimit)
        prefs.customInstructionsWarningDismissed = true
        prefs.unlimitedCustomInstructions = false
        XCTAssertTrue(prefs.customInstructionsOverLimit)
        XCTAssertFalse(prefs.customInstructionsWarningDismissed, "Turning the limit back on warns again")
        let reloaded = Preferences(defaults: defaults)
        XCTAssertEqual(reloaded.customInstructions, long, "Long saved text loads intact")
        XCTAssertTrue(reloaded.customInstructionsOverLimit)
        XCTAssertTrue(KKCopy.systemPrompt(diagrams: false, customInstructions: long)
            .hasSuffix("<user_instructions>\n" + long + "\n</user_instructions>"), "Sent in full")
        reloaded.unlimitedCustomInstructions = true
        reloaded.resetAdvanced()
        XCTAssertFalse(reloaded.unlimitedCustomInstructions, "Restore defaults turns the limit back on")
        XCTAssertEqual(reloaded.customInstructions, long)
    }

    @MainActor
    func testRequestsCarryCustomInstructions() {
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        prefs.customInstructions = "Be brief."
        let messages = ChatRequestBuilder.messages(for: [ChatMessage(role: .user, content: "hi")], firstImage: nil,
            systemPrompt: KKCopy.systemPrompt(diagrams: prefs.renderDiagrams, customInstructions: prefs.customInstructions))
        guard case .text(let system) = messages.first?.content else { return XCTFail("Missing system message") }
        XCTAssertTrue(system.contains("<user_instructions>\nBe brief.\n</user_instructions>"))
    }

    @MainActor
    func testNewPreferencesPersistAndAdvancedResetRestoresFocus() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let prefs = Preferences(defaults: defaults)
        XCTAssertTrue(prefs.focusOnAnswerComplete, "Focusing after an answer stays the default")
        XCTAssertEqual(prefs.customInstructions, "")
        prefs.focusOnAnswerComplete = false
        prefs.customInstructions = "Use metric units."
        let reloaded = Preferences(defaults: defaults)
        XCTAssertFalse(reloaded.focusOnAnswerComplete)
        XCTAssertEqual(reloaded.customInstructions, "Use metric units.")
        reloaded.resetAdvanced()
        reloaded.resetCustomization()
        XCTAssertTrue(reloaded.focusOnAnswerComplete)
        XCTAssertEqual(reloaded.customInstructions, "Use metric units.", "Restore defaults keeps inference settings")
    }

    @MainActor
    func testFinishedAnswerCaptureCanLeaveFocusAlone() throws {
        _ = NSApplication.shared
        let prefs = Preferences(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let screen = try XCTUnwrap(NSScreen.main)
        for focus in [true, false] {
            let controller = AnnotationController(preferences: prefs)
            var focused = 0
            controller.onFocusPopup = { focused += 1 }
            controller.begin(on: screen)
            controller.focusesPopupOnCapture = focus
            controller.receiveCapture(ScreenSnapshot(image: image, data: Data()))
            XCTAssertNotNil(controller.canvasPanel)
            XCTAssertEqual(focused, focus ? 1 : 0)
            controller.end()
        }
    }
}
