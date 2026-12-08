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

    @Published private(set) var entries: [UUID: Entry] = [:]
    /// The answer whose marks are on screen.
    @Published private(set) var visibleMessageID: UUID?
    /// Some marks are still under kk's window after trying to move it aside.
    @Published var occluded = false
    /// Why marks couldn't be shown, or a caution about them.
    @Published var notice: String?
    /// The mark to emphasize on screen, such as while hovering its chip.
    @Published var highlightedID: String?
    /// Color, text size, and line weight from Settings.
    @Published var markStyle = ScreenMarkStyle()
    private var coloredCache: [UUID: (key: String, marks: [AIAnnotation])] = [:]

    var onShow: ((UUID) -> Void)?
    var onHide: (() -> Void)?
    var onPeek: (() -> Void)?
    var onHighlight: ((String?) -> Void)?

    static let empty = AIAnnotationStore()

    /// The entry's marks in the colors they're drawn in. Dynamic colors depend on the capture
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
        if mode == .dynamic {
            for index in Set(marks.map(\.display)) where index < images.count {
                decoded[index] = ImageProcessor.cgImage(from: images[index])
            }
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
        entries[messageID] = nil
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

    func highlight(_ id: String?) {
        guard highlightedID != id else { return }
        highlightedID = id
        onHighlight?(id)
    }

    /// Called by the controller once marks are on screen.
    func markVisible(_ messageID: UUID?) {
        if visibleMessageID != messageID { visibleMessageID = messageID }
    }

    func markHidden() {
        if visibleMessageID != nil { visibleMessageID = nil }
        if occluded { occluded = false }
        if highlightedID != nil { highlightedID = nil }
    }

    func reset() {
        hide()
        notice = nil
        coloredCache = [:]
        if !entries.isEmpty { entries = [:] }
    }
}

extension EnvironmentValues {
    @Entry var kkScreenAnnotations: AIAnnotationStore? = nil
}
