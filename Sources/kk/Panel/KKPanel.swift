import AppKit
import WebKit

final class KKPanel: NSPanel {
    weak var promptEditor: NSTextView?
    var attachmentDropHandler: AttachmentDropHandler?

    func focusPrompt() {
        orderFrontRegardless()
        makeKey()
        if let promptEditor, promptEditor.isEditable { makeFirstResponder(promptEditor) }
    }

    var onExpandShortcut: ((NSEvent) -> Bool)?
    /// Called when the question field becomes first responder.
    var onPromptFocus: (() -> Void)?
    /// Called on the first user typing input for the current popup invocation.
    var onUserTyping: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onExpandShortcut?(event) == true { return }
        if event.type == .keyDown, event.keyCode == 53 {
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
                return
            }
            if attachedSheet == nil, shouldHandleEscapeDirectly() {
                cancelOperation(nil)
                return
            }
        }
        super.sendEvent(event)
    }

    private func shouldHandleEscapeDirectly() -> Bool {
        if let view = firstResponder as? NSView, view is WidgetWebView || view.enclosingWidgetWebView != nil {
            return false
        }
        if let input = firstResponder as? NSTextInputClient, input.hasMarkedText() {
            return false
        }
        if let text = firstResponder as? PromptTextView, text.onCancel != nil {
            return false
        }
        return true
    }

    var onEscape: (() -> Void)?
    var onCopyShortcut: (() -> Bool)?
    var onBeginDrag: (() -> Void)?
    var onDragFrame: ((NSRect, NSPoint) -> Void)?
    var onEndDrag: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "c" {
            if let text = firstResponder as? NSTextView, text.selectedRange().length > 0 {
                return super.performKeyEquivalent(with: event)
            }
            // An interactive widget has focus: copy its selection, not the answer.
            if let view = firstResponder as? NSView, view is WKWebView || view.enclosingWebView != nil {
                return super.performKeyEquivalent(with: event)
            }
            if onCopyShortcut?() == true { return true }
        }
        // Handle ⌘V here so pasted images and files attach even when the Edit menu would
        // disable Paste for a plain-text field.
        if event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           let editor = firstResponder as? PromptTextView, editor.pasteAttachments() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                cancelOperation(nil)
            }
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

private extension NSView {
    var enclosingWebView: WKWebView? {
        var view = superview
        while let current = view {
            if let web = current as? WKWebView { return web }
            view = current.superview
        }
        return nil
    }

    var enclosingWidgetWebView: WidgetWebView? {
        var view = superview
        while let current = view {
            if let web = current as? WidgetWebView { return web }
            view = current.superview
        }
        return nil
    }
}
