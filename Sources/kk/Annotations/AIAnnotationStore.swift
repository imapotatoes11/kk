import SwiftUI

/// The model's screen marks for each answer, and which set is on screen. Cards in the chat read
/// this; `AIAnnotationController` draws it.
@MainActor
final class AIAnnotationStore: ObservableObject {
    enum Verification: Equatable {
        /// The model looked at its marks drawn on the capture and confirmed them.
        case verified
        /// The model moved marks after seeing them drawn.
        case corrected
        /// Checking was off.
        case skipped
        case unverified(String)
    }

    enum Phase: Equatable {
        case checking(pass: Int)
        case ready(Verification)
    }

    struct Entry: Equatable {
        let messageID: UUID
        var marks: [AIAnnotation]
        var displays: [CapturedDisplay]
        /// The captures sent with the question, in display order.
        var images: [Data]
        var phase: Phase
        /// The block code keys these marks came from, so a card can find its entry.
        var codes: Set<String>
    }

    struct LinkHover: Equatable {
        let messageID: UUID
        let linkKey: String
        let markIDs: [String]
        /// The hovered text snippet's frame in AppKit screen coordinates (bottom-left origin).
        let sourceRect: CGRect
    }

    struct LinkTarget: Equatable {
        let messageID: UUID?
        let linkKey: String
        let markIDs: [String]
        /// Visible screen frame of the underlined link in AppKit screen coordinates (bottom-left origin).
        let screenRect: CGRect
    }

    @Published private(set) var entries: [UUID: Entry] = [:]
    /// The answer whose marks are on screen.
    @Published private(set) var visibleMessageID: UUID?
    /// Some marks are still under kk's window after trying to move it aside.
    @Published var occluded = false
    /// Why marks couldn't be shown, or a caution about them.
    @Published var notice: String?
    /// The marks currently emphasized on screen (from chip hover, screen mark hover, or inline link hover).
    @Published private(set) var highlightedIDs: Set<String> = []
    /// The currently hovered inline annotation link, if any.
    @Published private(set) var hoveredLink: LinkHover?
    /// The link key highlighted in response text as the destination of a reversed arrow.
    @Published private(set) var reverseHighlightedLinkKey: String?
    /// Color, text size, and line weight from Settings.
    @Published var markStyle = ScreenMarkStyle()
    /// When true, hovering stale underlines or a stale mark card overlays the original screenshot with marks.
    @Published var showStaleMarksOnOriginalScreenshot = false {
        didSet {
            guard oldValue != showStaleMarksOnOriginalScreenshot else { return }
            syncHighlights()
            onStalePreviewChange?()
        }
    }
    /// When true, hovering a screen annotation (on screen or via its chip) draws a reversed arrow to its visible underlined text.
    @Published var reverseArrowOnAnnotationHover = true {
        didSet {
            guard oldValue != reverseArrowOnAnnotationHover else { return }
            if !reverseArrowOnAnnotationHover {
                setReverseHighlightedLinkKey(nil)
            }
            onReverseHoverChange?()
        }
    }
    /// Answers whose marks are known to be stale (screen changed or display arrangement changed).
    @Published private(set) var staleMessageIDs: Set<UUID> = []
    /// The answer whose mark card section is currently hovered.
    @Published private(set) var hoveredCardMessageID: UUID?
    private var chipHighlightID: String?
    private var chipHighlightMessageID: UUID?
    private var screenHoveredMarkID: String?
    private var screenHoveredMessageID: UUID?
    private var linkTargetProviders: [ObjectIdentifier: @MainActor () -> [LinkTarget]] = [:]
    private var coloredCache: [UUID: (key: String, marks: [AIAnnotation])] = [:]

    var highlightedID: String? {
        chipHighlightID ?? (highlightedIDs.count == 1 ? highlightedIDs.first : nil)
    }

    func isHighlighted(_ id: String) -> Bool {
        highlightedIDs.contains(id)
    }

    var onShow: ((UUID) -> Void)?
    var onHide: (() -> Void)?
    var onPeek: (() -> Void)?
    var onHighlight: ((Set<String>) -> Void)?
    var onLinkHover: ((LinkHover?) -> Void)?
    var onReverseHoverChange: (() -> Void)?
    var onStalePreviewChange: (() -> Void)?

    func isStale(_ messageID: UUID) -> Bool {
        staleMessageIDs.contains(messageID)
    }

    func markStale(_ messageID: UUID) {
        guard entries[messageID] != nil else { return }
        if staleMessageIDs.insert(messageID).inserted {
            syncHighlights()
            onStalePreviewChange?()
        }
    }

    func clearStale(_ messageID: UUID) {
        let removed = staleMessageIDs.remove(messageID) != nil
        if hoveredCardMessageID == messageID {
            hoveredCardMessageID = nil
        }
        if removed {
            syncHighlights()
            onStalePreviewChange?()
        }
    }

    func setCardHover(_ messageID: UUID, hovering: Bool) {
        let next: UUID? = hovering ? messageID : (hoveredCardMessageID == messageID ? nil : hoveredCardMessageID)
        guard hoveredCardMessageID != next else { return }
        hoveredCardMessageID = next
        onStalePreviewChange?()
    }

    /// Resolves which stale message (if any) should currently be overlaid on its original screenshot.
    var activeStalePreview: (messageID: UUID, highlighted: Set<String>)? {
        guard showStaleMarksOnOriginalScreenshot else { return nil }
        if let hover = hoveredLink, staleMessageIDs.contains(hover.messageID), entries[hover.messageID] != nil {
            return (hover.messageID, Set(hover.markIDs))
        }
        if let messageID = chipHighlightMessageID, let chipHighlightID, staleMessageIDs.contains(messageID), entries[messageID] != nil {
            return (messageID, [chipHighlightID])
        }
        if let messageID = hoveredCardMessageID, staleMessageIDs.contains(messageID), entries[messageID] != nil {
            return (messageID, [])
        }
        return nil
    }

    static let empty = AIAnnotationStore()

    /// Resolves requested mark IDs against an answer's marks (in display colors).
    func resolveMarks(for ids: [String], in messageID: UUID?) -> (messageID: UUID, marks: [AIAnnotation])? {
        let entry: Entry? = {
            if let messageID { return entries[messageID] }
            if let visibleMessageID { return entries[visibleMessageID] }
            return entries.count == 1 ? entries.values.first : nil
        }()
        guard let entry else { return nil }
        let colored = displayMarks(entry)
        var seen: Set<String> = []
        var matched: [AIAnnotation] = []
        for raw in ids {
            let needle = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !needle.isEmpty else { continue }
            let found = colored.first { $0.id == needle }
                ?? colored.first { $0.id.caseInsensitiveCompare(needle) == .orderedSame }
                ?? Int(needle).flatMap { step in colored.first { $0.step == step } }
            if let found, seen.insert(found.id).inserted {
                matched.append(found)
            }
        }
        guard !matched.isEmpty else { return nil }
        return (entry.messageID, matched)
    }

    /// The entry's marks in the colors they're drawn in. Contrast shifts depend on the capture
    /// under each mark, so the overlay, preview, check image, and chips all agree.
    func displayMarks(_ entry: Entry) -> [AIAnnotation] {
        let key = "\(markStyle.color.rawValue)|\(entry.marks.hashValue)"
        if let cached = coloredCache[entry.messageID], cached.key == key { return cached.marks }
        let marks = Self.colored(entry.marks, mode: markStyle.color, images: entry.images)
        coloredCache[entry.messageID] = (key, marks)
        return marks
    }

    nonisolated static func colored(_ marks: [AIAnnotation], mode: ScreenMarkColor, images: [Data]) -> [AIAnnotation] {
        var decoded: [Int: CGImage] = [:]
        for index in Set(marks.map(\.display)) where index < images.count {
            decoded[index] = ImageProcessor.cgImage(from: images[index])
        }
        return AIAnnotationColoring.apply(mode, to: marks, images: decoded)
    }

    func entry(forCode code: String) -> Entry? {
        let key = MermaidExtractor.key(code)
        return entries.values.first { $0.codes.contains(key) }
    }

    func register(_ entry: Entry) {
        entries[entry.messageID] = entry
    }

    func update(_ messageID: UUID, _ change: (inout Entry) -> Void) {
        guard var entry = entries[messageID] else { return }
        change(&entry)
        if entries[messageID] != entry { entries[messageID] = entry }
    }

    func remove(_ messageID: UUID) {
        if visibleMessageID == messageID { hide() }
        staleMessageIDs.remove(messageID)
        if hoveredCardMessageID == messageID { hoveredCardMessageID = nil }
        if chipHighlightMessageID == messageID {
            chipHighlightMessageID = nil
            chipHighlightID = nil
        }
        entries[messageID] = nil
        onStalePreviewChange?()
    }

    func show(_ messageID: UUID) {
        guard entries[messageID] != nil else { return }
        onShow?(messageID)
    }

    func hide() {
        onHide?()
        markHidden()
    }

    func peek() { onPeek?() }

    func registerLinkTargetProvider(_ id: ObjectIdentifier, provider: @escaping @MainActor () -> [LinkTarget]) {
        linkTargetProviders[id] = provider
    }

    func unregisterLinkTargetProvider(_ id: ObjectIdentifier) {
        linkTargetProviders.removeValue(forKey: id)
    }

    func notifyLinkLayoutChanged() {
        guard activeReverseHover != nil else { return }
        onReverseHoverChange?()
    }

    func setReverseHighlightedLinkKey(_ linkKey: String?) {
        if reverseHighlightedLinkKey != linkKey {
            reverseHighlightedLinkKey = linkKey
        }
    }

    /// Returns the currently hovered mark that should draw a reversed arrow to response text, if enabled.
    var activeReverseHover: (messageID: UUID, markID: String)? {
        guard reverseArrowOnAnnotationHover else { return nil }
        if let messageID = screenHoveredMessageID, let markID = screenHoveredMarkID,
           messageID == visibleMessageID, entries[messageID] != nil {
            return (messageID, markID)
        }
        if let chipHighlightID,
           let messageID = chipHighlightMessageID ?? visibleMessageID,
           messageID == visibleMessageID, entries[messageID] != nil {
            return (messageID, chipHighlightID)
        }
        return nil
    }

    /// Finds the best visible underlined link in the response text referencing `markID` for `messageID`.
    /// Returns `nil` when no matching underline is currently visible on screen.
    func linkTarget(for markID: String, in messageID: UUID) -> LinkTarget? {
        var matches: [LinkTarget] = []
        for provider in linkTargetProviders.values {
            for target in provider() {
                guard !target.screenRect.isEmpty else { continue }
                guard target.messageID == nil || target.messageID == messageID else { continue }
                if target.markIDs.contains(where: { $0 == markID || $0.caseInsensitiveCompare(markID) == .orderedSame }) {
                    matches.append(target)
                }
            }
        }
        guard !matches.isEmpty else { return nil }
        // Prefer exact single-mark links, then topmost visible link on screen.
        return matches.min { lhs, rhs in
            if lhs.markIDs.count != rhs.markIDs.count {
                return lhs.markIDs.count < rhs.markIDs.count
            }
            if abs(lhs.screenRect.midY - rhs.screenRect.midY) > 1 {
                return lhs.screenRect.midY > rhs.screenRect.midY
            }
            return lhs.screenRect.minX < rhs.screenRect.minX
        }
    }

    func setScreenHoveredMark(_ id: String?, messageID: UUID?) {
        let nextMessageID = id == nil ? nil : messageID
        guard screenHoveredMarkID != id || screenHoveredMessageID != nextMessageID else { return }
        screenHoveredMarkID = id
        screenHoveredMessageID = nextMessageID
        syncHighlights()
        onReverseHoverChange?()
    }

    func highlight(_ id: String?, messageID: UUID? = nil) {
        let nextMessageID = id == nil ? nil : (messageID ?? visibleMessageID)
        guard chipHighlightID != id || chipHighlightMessageID != nextMessageID else { return }
        chipHighlightID = id
        chipHighlightMessageID = nextMessageID
        syncHighlights()
        onReverseHoverChange?()
        onStalePreviewChange?()
    }

    func setLinkHover(_ hover: LinkHover?) {
        guard hoveredLink != hover else { return }
        hoveredLink = hover
        syncHighlights()
        onLinkHover?(hover)
        onStalePreviewChange?()
    }

    func clearLinkHover(linkKey: String? = nil) {
        guard let current = hoveredLink else { return }
        if let linkKey, current.linkKey != linkKey { return }
        setLinkHover(nil)
    }

    private func syncHighlights() {
        var next: Set<String> = []
        if let chipHighlightID, chipHighlightMessageID == nil || chipHighlightMessageID == visibleMessageID || (showStaleMarksOnOriginalScreenshot && chipHighlightMessageID.map(isStale) == true) {
            next.insert(chipHighlightID)
        }
        if let screenHoveredMarkID, screenHoveredMessageID == visibleMessageID {
            next.insert(screenHoveredMarkID)
        }
        if let hover = hoveredLink, hover.messageID == visibleMessageID || (showStaleMarksOnOriginalScreenshot && isStale(hover.messageID)) {
            next.formUnion(hover.markIDs)
        }
        if highlightedIDs != next {
            highlightedIDs = next
            onHighlight?(next)
        }
    }

    /// Called by the controller once marks are on screen.
    func markVisible(_ messageID: UUID?) {
        if visibleMessageID != messageID { visibleMessageID = messageID }
        syncHighlights()
    }

    func markHidden() {
        if visibleMessageID != nil { visibleMessageID = nil }
        if occluded { occluded = false }
        hoveredCardMessageID = nil
        chipHighlightID = nil
        chipHighlightMessageID = nil
        screenHoveredMarkID = nil
        screenHoveredMessageID = nil
        setReverseHighlightedLinkKey(nil)
        if hoveredLink != nil {
            hoveredLink = nil
            onLinkHover?(nil)
        }
        if !highlightedIDs.isEmpty {
            highlightedIDs = []
            onHighlight?([])
        }
        onReverseHoverChange?()
        onStalePreviewChange?()
    }

    func reset() {
        hide()
        notice = nil
        coloredCache = [:]
        staleMessageIDs = []
        hoveredCardMessageID = nil
        chipHighlightMessageID = nil
        onStalePreviewChange?()
        if !entries.isEmpty { entries = [:] }
    }
}

extension EnvironmentValues {
    @Entry var kkScreenAnnotations: AIAnnotationStore? = nil
}
