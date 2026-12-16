import AppKit
import CoreGraphics

/// A display captured with a question, so marks placed on its image map back to the screen.
struct CapturedDisplay: Equatable, Sendable {
    let displayID: CGDirectDisplayID?
    /// The display's frame in AppKit screen coordinates (points, bottom-left origin) at capture.
    let frame: CGRect
    let name: String

    @MainActor
    init(screen: NSScreen) {
        displayID = DisplayResolver.displayID(for: screen)
        frame = screen.frame
        name = screen.localizedName
    }

    init(displayID: CGDirectDisplayID?, frame: CGRect, name: String) {
        self.displayID = displayID
        self.frame = frame
        self.name = name
    }
}

/// A mark the model asked to draw on the user's screen. Coordinates are normalized to 0–1000
/// across the captured image, measured from its top-left corner, which makes them independent
/// of Retina scale, kk's JPEG resizing, and any resizing the provider does.
struct AIAnnotation: Hashable, Sendable, Identifiable {
    enum Shape: Hashable, Sendable {
        case box(CGRect)
        case ellipse(CGRect)
        case arrow(from: CGPoint, to: CGPoint)
        case point(CGPoint)
    }

    var id: String
    /// The index of the screen capture in the question, starting at 0.
    var display: Int
    var shape: Shape
    /// The color family the model asked for, or red.
    var color: AnnotationColor
    var label: String?
    var step: Int?
    /// Whether the model picked `color` itself, which dynamic coloring keeps.
    var colorChosen = false
    /// The shade dynamic coloring adjusted `color` to, so the mark stands out from the screen.
    var shade: AIAnnotationColoring.RGB?

    /// The color the mark is drawn in.
    var paint: AIAnnotationColoring.RGB { shade ?? AIAnnotationColoring.RGB(color) }

    /// The area the shape covers, in normalized coordinates.
    var bounds: CGRect {
        switch shape {
        case .box(let rect), .ellipse(let rect): rect
        case .arrow(let from, let to): CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
        case .point(let point): CGRect(x: point.x, y: point.y, width: 0, height: 0)
        }
    }

    /// The spot the mark refers to: an arrow's tip, a point, or a shape's center.
    var target: CGPoint {
        switch shape {
        case .box(let rect), .ellipse(let rect): CGPoint(x: rect.midX, y: rect.midY)
        case .arrow(_, let to): to
        case .point(let point): point
        }
    }

    var kindName: String {
        switch shape {
        case .box: "box"
        case .ellipse: "ellipse"
        case .arrow: "arrow"
        case .point: "point"
        }
    }
}

/// Maps normalized mark coordinates to a canvas, such as a display in points or an image in
/// pixels. Canvases use a bottom-left origin, like AppKit views and Core Graphics bitmaps.
enum AIAnnotationGeometry {
    static let scale: CGFloat = 1000

    static func point(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x / scale * size.width, y: (1 - point.y / scale) * size.height)
    }

    static func rect(_ rect: CGRect, in size: CGSize) -> CGRect {
        CGRect(x: rect.minX / scale * size.width, y: (1 - rect.maxY / scale) * size.height,
               width: rect.width / scale * size.width, height: rect.height / scale * size.height)
    }

    /// A canvas rectangle in normalized coordinates (the inverse of `rect(_:in:)`).
    static func normalized(_ rect: CGRect, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        return CGRect(x: rect.minX / size.width * scale, y: (1 - rect.maxY / size.height) * scale,
                      width: rect.width / size.width * scale, height: rect.height / size.height * scale)
    }

    /// A canvas rectangle on a display, in global AppKit screen coordinates.
    static func screenRect(_ rect: CGRect, display frame: CGRect) -> CGRect {
        rect.offsetBy(dx: frame.minX, dy: frame.minY)
    }
}

/// Reads ```kk-annotate blocks. Forgiving about the JSON a model writes: trailing commas,
/// comments, alternative key names, inverted corners, 0–1 fractions, and out-of-range values.
enum AIAnnotationParser {
    static let language = "kk-annotate"
    /// Marks drawn per answer, so a confused model can't cover the screen.
    static let limit = 12

    /// Closed blocks only; a block cut off by Stop or a dropped connection is incomplete.
    static func blocks(in markdown: String) -> [MermaidExtractor.Block] {
        MermaidExtractor.fencedBlocks(in: markdown).filter { $0.language == language }
    }

    static func annotations(in markdown: String) -> [AIAnnotation] {
        var result: [AIAnnotation] = []
        for block in blocks(in: markdown) {
            result += parse(block.code) ?? []
        }
        return Array(uniquingIDs(result).prefix(limit))
    }

    /// The marks in one block, or nil when it isn't readable JSON.
    static func parse(_ json: String) -> [AIAnnotation]? {
        let trimmed = json.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed, .fragmentsAllowed]) else { return nil }
        let items: [Any]
        if let array = object as? [Any] { items = array }
        else if let dictionary = object as? [String: Any] {
            if let array = (dictionary["annotations"] ?? dictionary["marks"] ?? dictionary["items"]) as? [Any] { items = array }
            else if dictionary["kind"] != nil || dictionary["rect"] != nil || dictionary["point"] != nil || dictionary["to"] != nil { items = [dictionary] }
            else { return [] }
        } else { return nil }
        var result: [AIAnnotation] = []
        for (index, item) in items.enumerated() {
            guard let dictionary = item as? [String: Any], let mark = annotation(from: dictionary, index: index) else { continue }
            result.append(mark)
        }
        return Array(uniquingIDs(result).prefix(limit))
    }

    private static func annotation(from item: [String: Any], index: Int) -> AIAnnotation? {
        let kind = (item["kind"] ?? item["type"] ?? item["shape"]).flatMap { $0 as? String }?.lowercased() ?? ""
        var rect = rectangle(item["rect"] ?? item["box"] ?? item["bbox"] ?? item["bounds"] ?? item["region"])
        var from = point(item["from"] ?? item["start"] ?? item["tail"])
        var to = point(item["to"] ?? item["end"] ?? item["tip"] ?? item["head"])
        var single = point(item["point"] ?? item["at"] ?? item["center"] ?? item["position"])
        // Coordinates given as 0–1 fractions scale up before any shape is derived from them.
        let values = [rect.map { [$0.minX, $0.minY, $0.maxX, $0.maxY] }, from.map { [$0.x, $0.y] }, to.map { [$0.x, $0.y] }, single.map { [$0.x, $0.y] }]
            .compactMap { $0 }.flatMap { $0 }
        if !values.isEmpty, values.allSatisfy({ $0 >= 0 && $0 <= 1 }), values.contains(where: { $0 > 0 && $0 < 1 }) {
            let k = AIAnnotationGeometry.scale
            rect = rect.map { CGRect(x: $0.minX * k, y: $0.minY * k, width: $0.width * k, height: $0.height * k) }
            from = from.map { CGPoint(x: $0.x * k, y: $0.y * k) }
            to = to.map { CGPoint(x: $0.x * k, y: $0.y * k) }
            single = single.map { CGPoint(x: $0.x * k, y: $0.y * k) }
        }
        var shape: AIAnnotation.Shape?
        switch kind {
        case "box", "rect", "rectangle", "highlight", "square", "outline", "frame":
            shape = rect.map { .box($0) }
        case "ellipse", "circle", "oval", "ring":
            shape = rect.map { .ellipse($0) } ?? single.map { .ellipse(CGRect(x: $0.x - 20, y: $0.y - 20, width: 40, height: 40)) }
        case "arrow", "line", "pointer":
            if let from, let to { shape = .arrow(from: from, to: to) }
            else if let to = to ?? single { shape = .arrow(from: CGPoint(x: to.x - 60, y: to.y - 60), to: to) }
        case "point", "pin", "dot", "marker", "spot", "click", "target":
            shape = (single ?? to ?? rect.map { CGPoint(x: $0.midX, y: $0.midY) }).map { .point($0) }
        default:
            if let rect { shape = .box(rect) }
            else if let from, let to { shape = .arrow(from: from, to: to) }
            else if let single = single ?? to { shape = .point(single) }
        }
        guard var shape else { return nil }
        shape = sanitized(shape)
        let id: String = {
            if let text = item["id"] as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty { return String(text.trimmingCharacters(in: .whitespaces).prefix(12)) }
            if let number = item["id"] as? NSNumber { return number.stringValue }
            return String(index + 1)
        }()
        let label = (item["label"] ?? item["text"] ?? item["title"] ?? item["note"]).flatMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
        let requested = (item["color"] as? String).flatMap(annotationColor(named:))
        let display = ((item["display"] ?? item["screen"] ?? item["image"]) as? NSNumber)?.intValue ?? 0
        let step = (item["step"] as? NSNumber)?.intValue ?? (item["step"] as? String).flatMap { Int($0) }
        return AIAnnotation(id: id, display: max(0, display), shape: shape, color: requested ?? .red, label: label,
                            step: step.flatMap { (1...99).contains($0) ? $0 : nil }, colorChosen: requested != nil)
    }

    /// A palette color from a model-written name, accepting common near-synonyms.
    static func annotationColor(named name: String) -> AnnotationColor? {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        if let color = AnnotationColor(rawValue: key), AIAnnotationColoring.palette.contains(color) { return color }
        return switch key {
        case "crimson", "scarlet": .red
        case "amber", "gold": .yellow
        case "lime", "emerald": .green
        case "cyan", "teal", "azure", "sky": .blue
        case "violet", "lavender", "indigo": .purple
        default: nil
        }
    }

    private static func numbers(_ value: Any?) -> [CGFloat]? {
        if let array = value as? [Any] {
            let values = array.compactMap { ($0 as? NSNumber).map { CGFloat($0.doubleValue) } ?? ($0 as? String).flatMap { Double($0) }.map { CGFloat($0) } }
            return values.count == array.count ? values : nil
        }
        return nil
    }

    private static func point(_ value: Any?) -> CGPoint? {
        if let values = numbers(value), values.count >= 2 { return CGPoint(x: values[0], y: values[1]) }
        if let dictionary = value as? [String: Any],
           let x = (dictionary["x"] as? NSNumber)?.doubleValue, let y = (dictionary["y"] as? NSNumber)?.doubleValue {
            return CGPoint(x: x, y: y)
        }
        return nil
    }

    private static func rectangle(_ value: Any?) -> CGRect? {
        if let values = numbers(value), values.count >= 4 {
            return CGRect(x: min(values[0], values[2]), y: min(values[1], values[3]), width: abs(values[2] - values[0]), height: abs(values[3] - values[1]))
        }
        guard let dictionary = value as? [String: Any] else { return nil }
        func number(_ keys: String...) -> CGFloat? {
            for key in keys { if let value = (dictionary[key] as? NSNumber)?.doubleValue { return CGFloat(value) } }
            return nil
        }
        if let x1 = number("x1", "left"), let y1 = number("y1", "top"), let x2 = number("x2", "right"), let y2 = number("y2", "bottom") {
            return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
        }
        if let x = number("x"), let y = number("y"), let width = number("width", "w"), let height = number("height", "h") {
            return CGRect(x: x, y: y, width: width, height: height)
        }
        return nil
    }

    /// Clamps to the image and gives near-zero shapes a usable size.
    private static func sanitized(_ shape: AIAnnotation.Shape) -> AIAnnotation.Shape {
        func clamp(_ value: CGFloat) -> CGFloat { min(AIAnnotationGeometry.scale, max(0, value.rounded())) }
        func clamp(_ point: CGPoint) -> CGPoint { CGPoint(x: clamp(point.x), y: clamp(point.y)) }
        func clamp(_ rect: CGRect) -> CGRect {
            var r = CGRect(x: clamp(rect.minX), y: clamp(rect.minY), width: 0, height: 0)
            r.size = CGSize(width: clamp(rect.maxX) - r.minX, height: clamp(rect.maxY) - r.minY)
            // A box too small to see grows around its center.
            let minimum: CGFloat = 8
            if r.width < minimum { r = r.insetBy(dx: (r.width - minimum) / 2, dy: 0) }
            if r.height < minimum { r = r.insetBy(dx: 0, dy: (r.height - minimum) / 2) }
            return r
        }
        switch shape {
        case .box(let rect): return .box(clamp(rect))
        case .ellipse(let rect): return .ellipse(clamp(rect))
        case .arrow(let from, let to):
            let a = clamp(from), b = clamp(to)
            if hypot(b.x - a.x, b.y - a.y) < 6 { return .point(b) }
            return .arrow(from: a, to: b)
        case .point(let point): return .point(clamp(point))
        }
    }

    private static func uniquingIDs(_ marks: [AIAnnotation]) -> [AIAnnotation] {
        var seen: Set<String> = []
        var next = 1
        return marks.map { mark in
            var mark = mark
            while seen.contains(mark.id) {
                while seen.contains(String(next)) { next += 1 }
                mark.id = String(next)
            }
            seen.insert(mark.id)
            return mark
        }
    }

    // MARK: - Verification replies

    enum Verdict: Equatable {
        case confirmed
        case corrected([AIAnnotation])
        case unclear
    }

    static func verdict(_ reply: String) -> Verdict {
        let fences = MermaidExtractor.fencedBlocks(in: reply)
        for fence in fences where fence.language == language || fence.language == "json" || fence.language.isEmpty {
            if let marks = parse(fence.code), !marks.isEmpty { return .corrected(marks) }
        }
        let trimmed = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if fences.isEmpty, let marks = parse(trimmed), !marks.isEmpty { return .corrected(marks) }
        let words = trimmed.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
        if words.first == "ok" || words.first == "okay" || (words.count <= 6 && (words.contains("ok") || words.contains("correct"))) { return .confirmed }
        if let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8), options: [.json5Allowed]) as? [String: Any],
           (object["status"] as? String)?.lowercased() == "ok" { return .confirmed }
        return .unclear
    }

    /// The largest distance, in normalized units, any mark moved between two sets.
    static func largestMove(from old: [AIAnnotation], to new: [AIAnnotation]) -> CGFloat {
        new.map { mark in
            guard let previous = old.first(where: { $0.id == mark.id }) else { return AIAnnotationGeometry.scale }
            return hypot(mark.target.x - previous.target.x, mark.target.y - previous.target.y)
        }.max() ?? 0
    }

    // MARK: - Writing

    static func json(for marks: [AIAnnotation]) -> String {
        func number(_ value: CGFloat) -> String { String(Int(value.rounded())) }
        let items = marks.map { mark -> String in
            var fields = ["\"id\": \"\(mark.id)\"", "\"kind\": \"\(mark.kindName)\""]
            switch mark.shape {
            case .box(let r), .ellipse(let r): fields.append("\"rect\": [\(number(r.minX)), \(number(r.minY)), \(number(r.maxX)), \(number(r.maxY))]")
            case .arrow(let a, let b): fields.append("\"from\": [\(number(a.x)), \(number(a.y))], \"to\": [\(number(b.x)), \(number(b.y))]")
            case .point(let p): fields.append("\"point\": [\(number(p.x)), \(number(p.y))]")
            }
            if let label = mark.label, let data = try? JSONEncoder().encode(label), let encoded = String(data: data, encoding: .utf8) {
                fields.append("\"label\": \(encoded)")
            }
            if mark.colorChosen || mark.color != .red { fields.append("\"color\": \"\(mark.color.rawValue)\"") }
            if let step = mark.step { fields.append("\"step\": \(step)") }
            if mark.display != 0 { fields.append("\"display\": \(mark.display)") }
            return "    {" + fields.joined(separator: ", ") + "}"
        }
        return "{\n  \"annotations\": [\n" + items.joined(separator: ",\n") + "\n  ]\n}"
    }

    /// Puts `marks` in the first block and removes any other blocks.
    static func replacingBlocks(in markdown: String, with marks: [AIAnnotation]) -> String {
        let found = blocks(in: markdown)
        guard let first = found.first else { return markdown }
        var text = markdown
        for block in found.dropFirst().reversed() {
            text.removeSubrange(fenceRange(of: block, in: text))
        }
        let lines = json(for: marks).components(separatedBy: "\n").map { $0.isEmpty ? $0 : first.indent + $0 }
        text.replaceSubrange(first.codeRange, with: lines.joined(separator: "\n") + "\n")
        return text
    }

    /// Removes every block, complete or still streaming, and unwraps inline mark links for copying.
    static func stripping(_ markdown: String) -> String {
        var text = AIAnnotationLink.strippingLinks(in: markdown)
        guard text.contains(language) else { return text }
        for block in blocks(in: text).reversed() {
            text.removeSubrange(fenceRange(of: block, in: text))
        }
        // An unclosed block at the end (a stopped answer).
        if let range = text.range(of: "```\(language)", options: .backwards), !text[range.upperBound...].contains("```") {
            var start = range.lowerBound
            while start > text.startIndex, text[text.index(before: start)] == " " { start = text.index(before: start) }
            text.removeSubrange(start...)
        }
        while text.contains("\n\n\n") { text = text.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// From the start of the opening fence line through the end of the closing fence line.
    private static func fenceRange(of block: MermaidExtractor.Block, in text: String) -> Range<String.Index> {
        var start = block.codeRange.lowerBound
        if start > text.startIndex { start = text.index(before: start) } // the opening fence's newline
        while start > text.startIndex, text[text.index(before: start)] != "\n" { start = text.index(before: start) }
        var end = block.codeRange.upperBound
        while end < text.endIndex, text[end] != "\n" { end = text.index(after: end) }
        if end < text.endIndex { end = text.index(after: end) }
        return start..<end
    }
}
