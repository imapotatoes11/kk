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
        case arrow(from: CGPoint, to: CGPoint, control: CGPoint? = nil)
        case point(CGPoint)
        case check(CGPoint, size: CGFloat = 32)
        case cross(CGPoint, size: CGFloat = 32)
        case text(at: CGPoint, text: String)
    }

    var id: String
    /// The index of the screen capture in the question, starting at 0.
    var display: Int
    var shape: Shape
    /// The color family the model asked for, or the shape's default (green for check, red otherwise).
    var color: AnnotationColor
    var label: String?
    var step: Int?
    /// Whether the model picked `color` itself, which contrast adjustment keeps.
    var colorChosen = false
    /// The shade contrast adjustment moved `color` to, so the mark stands out from the screen.
    var shade: AIAnnotationColoring.RGB?

    /// The color the mark is drawn in.
    var paint: AIAnnotationColoring.RGB { shade ?? AIAnnotationColoring.RGB(color) }

    /// Whether `color` comes from the model or from a shape with a semantic default (check/x).
    var hasSemanticColor: Bool {
        if colorChosen { return true }
        switch shape {
        case .check, .cross: return true
        default: return false
        }
    }

    /// The default color family for a shape when the model didn't specify one.
    static func defaultColor(for shape: Shape) -> AnnotationColor {
        if case .check = shape { return .green }
        return .red
    }

    /// Text shown for this mark in compact chat chips.
    var chipText: String? {
        if let label, !label.isEmpty { return label }
        if case .text(_, let text) = shape { return text }
        return nil
    }

    /// The area the shape covers, in normalized coordinates.
    var bounds: CGRect {
        switch shape {
        case .box(let rect), .ellipse(let rect): return rect
        case .arrow(let from, let to, let control):
            if let control {
                let xs = [from.x, control.x, to.x]
                let ys = [from.y, control.y, to.y]
                let minX = xs.min()!, maxX = xs.max()!
                let minY = ys.min()!, maxY = ys.max()!
                return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
            return CGRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y))
        case .point(let point): return CGRect(x: point.x, y: point.y, width: 0, height: 0)
        case .check(let center, let size), .cross(let center, let size):
            return CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        case .text(let at, _):
            return CGRect(x: at.x, y: at.y, width: 0, height: 0)
        }
    }

    /// The spot the mark refers to: an arrow's tip, a point/symbol/text anchor, or a shape's center.
    var target: CGPoint {
        switch shape {
        case .box(let rect), .ellipse(let rect): CGPoint(x: rect.midX, y: rect.midY)
        case .arrow(_, let to, _): to
        case .point(let point), .check(let point, _), .cross(let point, _), .text(let point, _): point
        }
    }

    var kindName: String {
        switch shape {
        case .box: "box"
        case .ellipse: "ellipse"
        case .arrow: "arrow"
        case .point: "point"
        case .check: "check"
        case .cross: "x"
        case .text: "text"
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
        let kind = (item["kind"] ?? item["type"] ?? item["shape"]).flatMap { $0 as? String }?.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var rect = rectangle(item["rect"] ?? item["box"] ?? item["bbox"] ?? item["bounds"] ?? item["region"])
        var from = point(item["from"] ?? item["start"] ?? item["tail"])
        var to = point(item["to"] ?? item["end"] ?? item["tip"] ?? item["head"])
        var control = point(item["control"] ?? item["via"] ?? item["mid"] ?? item["cp"] ?? item["bend_point"])
        var single = point(item["point"] ?? item["at"] ?? item["center"] ?? item["position"])
        var symbolSize = (item["size"] as? NSNumber).map { CGFloat($0.doubleValue) }
            ?? (item["size"] as? String).flatMap { Double($0) }.map { CGFloat($0) }
        // Coordinates given as 0–1 fractions scale up before any shape is derived from them.
        let values = [
            rect.map { [$0.minX, $0.minY, $0.maxX, $0.maxY] },
            from.map { [$0.x, $0.y] },
            to.map { [$0.x, $0.y] },
            control.map { [$0.x, $0.y] },
            single.map { [$0.x, $0.y] }
        ].compactMap { $0 }.flatMap { $0 }
        if !values.isEmpty, values.allSatisfy({ $0 >= 0 && $0 <= 1 }), values.contains(where: { $0 > 0 && $0 < 1 }) {
            let k = AIAnnotationGeometry.scale
            rect = rect.map { CGRect(x: $0.minX * k, y: $0.minY * k, width: $0.width * k, height: $0.height * k) }
            from = from.map { CGPoint(x: $0.x * k, y: $0.y * k) }
            to = to.map { CGPoint(x: $0.x * k, y: $0.y * k) }
            control = control.map { CGPoint(x: $0.x * k, y: $0.y * k) }
            single = single.map { CGPoint(x: $0.x * k, y: $0.y * k) }
            if let size = symbolSize, size > 0, size < 1 { symbolSize = size * k }
        }
        let curveAmount: CGFloat? = {
            if let number = item["curve"] as? NSNumber {
                if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? 0.25 : nil }
                return CGFloat(number.doubleValue)
            }
            if let string = item["curve"] as? String, let parsed = Double(string) { return CGFloat(parsed) }
            if let curved = item["curved"] as? Bool, curved { return 0.25 }
            if let curved = item["curved"] as? NSNumber, curved.boolValue { return 0.25 }
            return nil
        }()
        let noteText = (item["text"] ?? item["content"] ?? item["note"] ?? item["label"] ?? item["title"]).flatMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(200)) }
        let label = (item["label"] ?? item["text"] ?? item["title"] ?? item["note"]).flatMap { $0 as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : String($0.prefix(60)) }
        let defaultSymbolSize: CGFloat = 32
        var shape: AIAnnotation.Shape?
        switch kind {
        case "box", "rect", "rectangle", "highlight", "square", "outline", "frame":
            shape = rect.map { .box($0) }
        case "ellipse", "circle", "oval", "ring":
            shape = rect.map { .ellipse($0) } ?? single.map { .ellipse(CGRect(x: $0.x - 20, y: $0.y - 20, width: 40, height: 40)) }
        case "arrow", "line", "pointer", "curved_arrow", "curved-arrow", "curve", "arc":
            let startPoint: CGPoint?
            let endPoint: CGPoint?
            if let from, let to { startPoint = from; endPoint = to }
            else if let tip = to ?? single { startPoint = CGPoint(x: tip.x - 60, y: tip.y - 60); endPoint = tip }
            else { startPoint = nil; endPoint = nil }
            if let startPoint, let endPoint {
                let implicitCurve = ["curved_arrow", "curved-arrow", "curve", "arc"].contains(kind) ? CGFloat(0.25) : nil
                let resolvedControl = control ?? (curveAmount ?? implicitCurve).flatMap { curvedControl(from: startPoint, to: endPoint, amount: $0) }
                shape = .arrow(from: startPoint, to: endPoint, control: resolvedControl)
            }
        case "point", "pin", "dot", "marker", "spot", "click", "target":
            shape = (single ?? to ?? rect.map { CGPoint(x: $0.midX, y: $0.midY) }).map { .point($0) }
        case "check", "checkmark", "tick", "correct", "ok", "pass":
            if let center = single ?? to {
                shape = .check(center, size: symbolSize ?? defaultSymbolSize)
            } else if let rect {
                shape = .check(CGPoint(x: rect.midX, y: rect.midY), size: max(rect.width, rect.height))
            }
        case "x", "cross", "xmark", "wrong", "incorrect", "error", "fail", "no":
            if let center = single ?? to {
                shape = .cross(center, size: symbolSize ?? defaultSymbolSize)
            } else if let rect {
                shape = .cross(CGPoint(x: rect.midX, y: rect.midY), size: max(rect.width, rect.height))
            }
        case "text", "note", "caption", "comment", "callout":
            if let anchor = single ?? to ?? rect.map({ CGPoint(x: $0.midX, y: $0.midY) }), let noteText {
                shape = .text(at: anchor, text: noteText)
            }
        default:
            if let rect { shape = .box(rect) }
            else if let from, let to {
                let resolvedControl = control ?? curveAmount.flatMap { curvedControl(from: from, to: to, amount: $0) }
                shape = .arrow(from: from, to: to, control: resolvedControl)
            }
            else if let single = single ?? to {
                if item["text"] != nil || item["content"] != nil, let noteText { shape = .text(at: single, text: noteText) }
                else { shape = .point(single) }
            }
        }
        guard var shape else { return nil }
        shape = sanitized(shape)
        let id: String = {
            if let text = item["id"] as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty { return String(text.trimmingCharacters(in: .whitespaces).prefix(12)) }
            if let number = item["id"] as? NSNumber { return number.stringValue }
            return String(index + 1)
        }()
        // For text marks, don't duplicate the note body as a separate pill label.
        let resolvedLabel: String? = {
            if case .text = shape { return nil }
            return label
        }()
        let requested = (item["color"] as? String).flatMap(annotationColor(named:))
        let display = ((item["display"] ?? item["screen"] ?? item["image"]) as? NSNumber)?.intValue ?? 0
        let step = (item["step"] as? NSNumber)?.intValue ?? (item["step"] as? String).flatMap { Int($0) }
        return AIAnnotation(id: id, display: max(0, display), shape: shape,
                            color: requested ?? AIAnnotation.defaultColor(for: shape), label: resolvedLabel,
                            step: step.flatMap { (1...99).contains($0) ? $0 : nil }, colorChosen: requested != nil)
    }

    private static func curvedControl(from a: CGPoint, to b: CGPoint, amount: CGFloat) -> CGPoint? {
        guard abs(amount) > 0.001 else { return nil }
        let dx = b.x - a.x, dy = b.y - a.y
        let length = hypot(dx, dy)
        guard length >= 6 else { return nil }
        let clamped = max(-0.8, min(0.8, amount))
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        let nx = -dy / length, ny = dx / length
        return CGPoint(x: mid.x + nx * clamped * length, y: mid.y + ny * clamped * length)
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
        func clampSymbol(_ size: CGFloat) -> CGFloat { min(120, max(18, size.rounded())) }
        switch shape {
        case .box(let rect): return .box(clamp(rect))
        case .ellipse(let rect): return .ellipse(clamp(rect))
        case .arrow(let from, let to, let control):
            let a = clamp(from), b = clamp(to)
            if hypot(b.x - a.x, b.y - a.y) < 6 { return .point(b) }
            let c = control.map(clamp)
            // Treat a control point collinear with the midpoint as a straight arrow.
            if let c {
                let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
                if hypot(c.x - mid.x, c.y - mid.y) < 2 { return .arrow(from: a, to: b, control: nil) }
            }
            return .arrow(from: a, to: b, control: c)
        case .point(let point): return .point(clamp(point))
        case .check(let center, let size): return .check(clamp(center), size: clampSymbol(size))
        case .cross(let center, let size): return .cross(clamp(center), size: clampSymbol(size))
        case .text(let at, let text): return .text(at: clamp(at), text: text)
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
            case .arrow(let a, let b, let c):
                fields.append("\"from\": [\(number(a.x)), \(number(a.y))], \"to\": [\(number(b.x)), \(number(b.y))]")
                if let c { fields.append("\"control\": [\(number(c.x)), \(number(c.y))]") }
            case .point(let p): fields.append("\"point\": [\(number(p.x)), \(number(p.y))]")
            case .check(let p, let size), .cross(let p, let size):
                fields.append("\"point\": [\(number(p.x)), \(number(p.y))]")
                if abs(size - 32) >= 1 { fields.append("\"size\": \(number(size))") }
            case .text(let p, let text):
                fields.append("\"point\": [\(number(p.x)), \(number(p.y))]")
                if let data = try? JSONEncoder().encode(text), let encoded = String(data: data, encoding: .utf8) {
                    fields.append("\"text\": \(encoded)")
                }
            }
            if let label = mark.label, let data = try? JSONEncoder().encode(label), let encoded = String(data: data, encoding: .utf8) {
                fields.append("\"label\": \(encoded)")
            }
            if mark.colorChosen || mark.color != AIAnnotation.defaultColor(for: mark.shape) { fields.append("\"color\": \"\(mark.color.rawValue)\"") }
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
