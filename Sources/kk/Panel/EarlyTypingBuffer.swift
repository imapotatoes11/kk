import AppKit
import Carbon.HIToolbox

/// Keeps what the user types while the popup is opening, before its question field can take
/// keystrokes, and puts it at the start of the question once the field is focused.
///
/// The popup is key as soon as it appears, but its SwiftUI question field is created and focused
/// a moment later, and placement can rebuild the layout. Keys pressed in between would reach
/// the panel with no text view to receive them. Only keys kk receives can be kept: anything typed
/// before the popup becomes key still goes to the previous app.
@MainActor
final class EarlyTypingBuffer {
    /// How long after opening to keep watching. Long enough for capture and blank-space placement.
    static let window: Duration = .seconds(3)

    private(set) var text = ""
    private weak var panel: KKPanel?
    private var monitor: Any?
    private var timeout: Task<Void, Never>?

    /// Whether keys can be kept as typed; replaceable for tests.
    var typingIsBufferable: () -> Bool = EarlyTypingBuffer.usesKeyboardLayout
    /// Notified when a printable or delete keystroke is captured before prompt focus.
    var onUserTyping: (() -> Void)?

    var isActive: Bool { monitor != nil }

    func begin(for panel: KKPanel) {
        end()
        self.panel = panel
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) ?? event
        }
        timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(for: Self.window)
            guard !Task.isCancelled, let self else { return }
            self.flush()
            self.end()
        }
    }

    func end() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        timeout?.cancel()
        timeout = nil
        text = ""
    }

    /// Called when the question field becomes first responder.
    func promptDidFocus() {
        guard isActive else { return }
        // Becoming first responder is mid-way through a focus change; insert after it completes.
        // Once the field has taken keys, the popup is open and later keys are the user's to route.
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, self.readyPrompt(in: panel) != nil else { return }
            self.flush()
            self.end()
        }
    }

    /// Returns nil to keep a key for the question, or the event to deliver it normally.
    func handle(_ event: NSEvent) -> NSEvent? {
        guard let panel else { end(); return event }
        if readyPrompt(in: panel) != nil {
            flush()
            end()
            return event
        }
        // Keys for other kk windows, and for any other text field in the popup, are theirs.
        // Option keys pass too, so Option shortcuts (expand, annotate) still work.
        guard (event.window ?? NSApp.keyWindow) === panel, !(panel.firstResponder is NSText),
              !event.modifierFlags.contains(.option), typingIsBufferable() else { return event }
        if event.keyCode == UInt16(kVK_Delete), Self.plainModifiers(event) {
            guard !text.isEmpty else { return event }
            text.removeLast()
            onUserTyping?()
            return nil
        }
        guard let typed = Self.typedText(event) else { return event }
        text += typed
        onUserTyping?()
        return nil
    }

    private func readyPrompt(in panel: KKPanel) -> NSTextView? {
        guard let prompt = panel.promptEditor, prompt.window === panel, prompt.isEditable,
              panel.firstResponder === prompt else { return nil }
        return prompt
    }

    /// Puts kept keys before anything already in the field, as they were typed first.
    private func flush() {
        guard !text.isEmpty, let panel, let prompt = readyPrompt(in: panel) else { return }
        let kept = text
        text = ""
        prompt.insertText(kept, replacementRange: NSRange(location: 0, length: 0))
        prompt.setSelectedRange(NSRange(location: (prompt.string as NSString).length, length: 0))
        prompt.scrollRangeToVisible(prompt.selectedRange())
    }

    // MARK: - Keys

    private static func plainModifiers(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .function]).isEmpty
    }

    /// Printable text from a key press, or nil for shortcuts, Return, Escape, Tab, and arrows.
    static func typedText(_ event: NSEvent) -> String? {
        guard plainModifiers(event), let characters = event.characters, !characters.isEmpty else { return nil }
        let printable = characters.unicodeScalars.allSatisfy { scalar in
            !CharacterSet.controlCharacters.contains(scalar) && !(0xF700...0xF8FF).contains(scalar.value)
        }
        return printable ? characters : nil
    }

    /// Input methods such as Pinyin or Kana compose text in the focused field, so their raw keys
    /// can't be kept meaningfully. Only plain keyboard layouts are buffered.
    nonisolated static func usesKeyboardLayout() -> Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceType) else { return true }
        let type = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue()
        return CFEqual(type, kTISTypeKeyboardLayout)
    }
}
