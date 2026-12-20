import AppKit
import CoreGraphics
import CoreText

/// Draws model marks. The live overlay, the preview, and the image sent back for checking all use
/// this code, so the model checks exactly what the user will see.
enum AIAnnotationRenderer {
    struct Style {
        /// Multiplies line widths and text sizes: 1 for a display in points, more for pixels.
        var scale: CGFloat = 1
        var showIDs = false
        var highlighted: Set<String> = []
        /// Multiplies label and badge text (the user's text size setting).
        var textScale: CGFloat = 1
        /// Stroke width in points before `scale`.
        var lineWidth: CGFloat = 3

        init(scale: CGFloat = 1, showIDs: Bool = false, highlighted: Set<String> = [], markStyle: ScreenMarkStyle = ScreenMarkStyle()) {
            self.scale = scale
            self.showIDs = showIDs
            self.highlighted = highlighted
            textScale = markStyle.textScale
            lineWidth = markStyle.lineWidth
        }

        /// Text measurements: the display scale times the user's text size.
        var text: CGFloat { scale * textScale }
    }

    // MARK: - Layout

    struct Layout {
        var shapes: [String: CGRect] = [:]
        var labels: [String: CGRect] = [:]
        var badges: [String: CGRect] = [:]
    }

    static func font(size: CGFloat, weight: NSFont.Weight = .semibold) -> CTFont {
        NSFont.systemFont(ofSize: size, weight: weight) as CTFont
    }

    static func textSize(_ text: String, font: CTFont) -> CGSize {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let bounds = CTLineGetTypographicBounds(line, nil, nil, nil)
        return CGSize(width: ceil(bounds), height: ceil(CTFontGetAscent(font) + CTFontGetDescent(font)))
    }

    /// Where each shape, label, and badge goes on a canvas of `size` (bottom-left origin). Labels
    /// stay inside the canvas and avoid each other and the shapes they describe.
    static func layout(_ marks: [AIAnnotation], size: CGSize, style: Style) -> Layout {
        var layout = Layout()
        let inset = 8 * style.scale
        let bounds = CGRect(origin: .zero, size: size).insetBy(dx: inset, dy: inset)
        let labelFont = font(size: 13 * style.text)
        let noteFont = font(size: 13 * style.text, weight: .medium)
        var noteLines: [String: (lines: [CTLine], size: CGSize)] = [:]
        for mark in marks {
            if case .text(_, let text) = mark.shape {
                let maxTextWidth = max(80 * style.text, min(320 * style.text, bounds.width - 20 * style.text))
                let wrapped = wrappedLines(text, font: noteFont, maxWidth: maxTextWidth, lineSpacing: 2 * style.text)
                let padX = 10 * style.text
                let padY = 6 * style.text
                let cardSize = CGSize(width: min(bounds.width, wrapped.size.width + 2 * padX),
                                      height: min(bounds.height, wrapped.size.height + 2 * padY))
                noteLines[mark.id] = (wrapped.lines, cardSize)
            } else {
                layout.shapes[mark.id] = shapeRect(mark, size: size, scale: style.scale)
            }
        }
        var placed: [CGRect] = []
        // Place text notes first so pill labels avoid covering them.
        for mark in marks {
            if case .text(let at, _) = mark.shape, let note = noteLines[mark.id] {
                let anchor = AIAnnotationGeometry.point(at, in: size)
                let centered = CGRect(x: anchor.x - note.size.width / 2, y: anchor.y - note.size.height / 2,
                                      width: note.size.width, height: note.size.height)
                let clamped = clamp(centered, into: bounds)
                let chosen = placed.contains(where: { $0.intersects(clamped) })
                    ? nudged(clamped, avoiding: placed, within: bounds)
                    : clamped
                layout.shapes[mark.id] = chosen
                placed.append(chosen)
            }
        }
        for mark in marks {
            guard let shape = layout.shapes[mark.id] else { continue }
            let badgeSize = 22 * style.text
            if mark.step != nil || style.showIDs {
                let corner: CGPoint
                switch mark.shape {
                case .arrow(let from, _, _):
                    let tail = AIAnnotationGeometry.point(from, in: size)
                    corner = CGPoint(x: tail.x - badgeSize / 2, y: tail.y - badgeSize / 2)
                case .point, .check, .cross:
                    corner = CGPoint(x: shape.maxX - badgeSize * 0.3, y: shape.maxY - badgeSize * 0.3)
                default:
                    corner = CGPoint(x: shape.minX - badgeSize * 0.5, y: shape.maxY - badgeSize * 0.5)
                }
                var badge = CGRect(origin: corner, size: CGSize(width: badgeSize, height: badgeSize))
                if style.showIDs {
                    let width = textSize("#\(mark.id)", font: font(size: 11 * style.text, weight: .bold)).width + 10 * style.text
                    badge.size.width = max(badgeSize, width)
                }
                layout.badges[mark.id] = clamp(badge, into: bounds)
            }
            if case .text = mark.shape { continue }
            guard let label = mark.label else { continue }
            let text = textSize(label, font: labelFont)
            let pill = CGSize(width: min(text.width + 16 * style.text, bounds.width), height: text.height + 8 * style.text)
            let gap = 6 * style.scale
            var anchor = shape
            if case .arrow(let from, _, _) = mark.shape {
                // Arrow labels sit at the tail, away from what the arrow points to.
                let tail = AIAnnotationGeometry.point(from, in: size)
                anchor = CGRect(x: tail.x, y: tail.y, width: 0, height: 0).insetBy(dx: -6 * style.scale, dy: -6 * style.scale)
            }
            let candidates = [
                CGRect(x: anchor.midX - pill.width / 2, y: anchor.maxY + gap, width: pill.width, height: pill.height),
                CGRect(x: anchor.midX - pill.width / 2, y: anchor.minY - gap - pill.height, width: pill.width, height: pill.height),
                CGRect(x: anchor.maxX + gap, y: anchor.midY - pill.height / 2, width: pill.width, height: pill.height),
                CGRect(x: anchor.minX - gap - pill.width, y: anchor.midY - pill.height / 2, width: pill.width, height: pill.height),
                CGRect(x: anchor.minX, y: anchor.maxY + gap, width: pill.width, height: pill.height),
                CGRect(x: anchor.maxX - pill.width, y: anchor.minY - gap - pill.height, width: pill.width, height: pill.height)
            ]
            let others = layout.shapes.filter { $0.key != mark.id }.map(\.value)
            let chosen = candidates.first { candidate in
                bounds.contains(candidate) && !placed.contains { $0.intersects(candidate) } && !others.contains { $0.intersects(candidate) }
            } ?? candidates.first { candidate in bounds.contains(candidate) && !placed.contains { $0.intersects(candidate) } }
                ?? nudged(clamp(candidates[0], into: bounds), avoiding: placed, within: bounds)
            placed.append(chosen)
            layout.labels[mark.id] = chosen
        }
        return layout
    }

    private static func clamp(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        var rect = rect
        rect.origin.x = min(max(rect.minX, bounds.minX), max(bounds.minX, bounds.maxX - rect.width))
        rect.origin.y = min(max(rect.minY, bounds.minY), max(bounds.minY, bounds.maxY - rect.height))
        return rect
    }

    /// Slides a label down until it clears the labels already placed.
    private static func nudged(_ rect: CGRect, avoiding placed: [CGRect], within bounds: CGRect) -> CGRect {
        var rect = rect
        var attempts = 0
        while let blocking = placed.first(where: { $0.intersects(rect) }), attempts < 12 {
            rect.origin.y = blocking.minY - rect.height - 4
            if rect.minY < bounds.minY { rect.origin.y = blocking.maxY + 4 }
            rect = clamp(rect, into: bounds)
            attempts += 1
        }
        return rect
    }

    static func shapeRect(_ mark: AIAnnotation, size: CGSize, scale: CGFloat) -> CGRect {
        switch mark.shape {
        case .box(let rect), .ellipse(let rect):
            return AIAnnotationGeometry.rect(rect, in: size)
        case .arrow(let from, let to, let control):
            let a = AIAnnotationGeometry.point(from, in: size), b = AIAnnotationGeometry.point(to, in: size)
            if let control {
                let c = AIAnnotationGeometry.point(control, in: size)
                let xs = [a.x, c.x, b.x], ys = [a.y, c.y, b.y]
                let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
                return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            }
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        case .point(let point):
            let center = AIAnnotationGeometry.point(point, in: size)
            let radius = 16 * scale
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        case .check(let point, let symbolSize), .cross(let point, let symbolSize):
            let center = AIAnnotationGeometry.point(point, in: size)
            let radius = symbolRadius(symbolSize, in: size, scale: scale)
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        case .text(let point, let text):
            let center = AIAnnotationGeometry.point(point, in: size)
            let noteFont = font(size: 13 * scale, weight: .medium)
            let wrapped = wrappedLines(text, font: noteFont, maxWidth: max(80 * scale, min(320 * scale, size.width - 36 * scale)), lineSpacing: 2 * scale)
            let width = wrapped.size.width + 20 * scale
            let height = wrapped.size.height + 12 * scale
            return CGRect(x: center.x - width / 2, y: center.y - height / 2, width: width, height: height)
        }
    }

    static func symbolRadius(_ normalizedSize: CGFloat, in size: CGSize, scale: CGFloat) -> CGFloat {
        let shortEdge = min(size.width, size.height)
        return max(12 * scale, normalizedSize / AIAnnotationGeometry.scale * shortEdge * 0.5)
    }

    private static func quadPoint(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint, t: CGFloat) -> CGPoint {
        let u = 1 - t
        return CGPoint(
            x: u * u * a.x + 2 * u * t * c.x + t * t * b.x,
            y: u * u * a.y + 2 * u * t * c.y + t * t * b.y
        )
    }

    /// Canvas areas a mark visibly occupies, for keeping kk's window out of the way. Arrows are
    /// covered by small boxes along the shaft rather than their whole diagonal bounding box.
    static func footprints(_ marks: [AIAnnotation], size: CGSize, style: Style = Style()) -> [CGRect] {
        let layout = layout(marks, size: size, style: style)
        var rects: [CGRect] = []
        for mark in marks {
            switch mark.shape {
            case .arrow(let from, let to, let control):
                let a = AIAnnotationGeometry.point(from, in: size), b = AIAnnotationGeometry.point(to, in: size)
                let c = control.map { AIAnnotationGeometry.point($0, in: size) }
                let length: CGFloat = {
                    if let c { return hypot(c.x - a.x, c.y - a.y) + hypot(b.x - c.x, b.y - c.y) }
                    return hypot(b.x - a.x, b.y - a.y)
                }()
                let steps = max(1, Int(length / (24 * style.scale)))
                for index in 0...steps {
                    let t = CGFloat(index) / CGFloat(steps)
                    let point = c.map { quadPoint(a, $0, b, t: t) }
                        ?? CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    rects.append(CGRect(x: point.x - 14, y: point.y - 14, width: 28, height: 28))
                }
            default:
                if let shape = layout.shapes[mark.id] { rects.append(shape.insetBy(dx: -6, dy: -6)) }
            }
            if let label = layout.labels[mark.id] { rects.append(label) }
            if let badge = layout.badges[mark.id] { rects.append(badge) }
        }
        return rects
    }

    // MARK: - Drawing

    static func draw(_ marks: [AIAnnotation], in context: CGContext, size: CGSize, style: Style = Style()) {
        let layout = layout(marks, size: size, style: style)
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for mark in marks {
            if case .text = mark.shape { continue }
            drawShape(mark, layout: layout, in: context, size: size, style: style)
        }
        for mark in marks {
            if case .text(_, let text) = mark.shape, let rect = layout.shapes[mark.id] {
                drawTextNote(text, mark: mark, in: rect, context: context, style: style, highlighted: style.highlighted.contains(mark.id))
            }
            if let rect = layout.labels[mark.id], let label = mark.label { drawLabel(label, mark: mark, in: rect, context: context, style: style) }
            if let rect = layout.badges[mark.id] {
                let text = style.showIDs ? "#\(mark.id)" : (mark.step.map(String.init) ?? "")
                drawBadge(text, color: mark.paint, in: rect, context: context, style: style)
            }
        }
    }

    private static func casing(_ context: CGContext, width: CGFloat) {
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.5))
        context.setLineWidth(width)
    }

    private static func drawShape(_ mark: AIAnnotation, layout: Layout, in context: CGContext, size: CGSize, style: Style) {
        let scale = style.scale
        let line = style.lineWidth * scale
        let color = mark.paint.cgColor
        let highlighted = style.highlighted.contains(mark.id)
        let path = CGMutablePath()
        var fill: CGPath?
        var arrowHead: CGPath?
        var strokeWidth = line
        switch mark.shape {
        case .box(let rect):
            let r = AIAnnotationGeometry.rect(rect, in: size).insetBy(dx: -2 * scale, dy: -2 * scale)
            let radius = min(6 * scale, r.width / 2, r.height / 2)
            path.addRoundedRect(in: r, cornerWidth: radius, cornerHeight: radius)
            fill = path
        case .ellipse(let rect):
            let r = AIAnnotationGeometry.rect(rect, in: size).insetBy(dx: -4 * scale, dy: -4 * scale)
            path.addEllipse(in: r)
            fill = path
        case .arrow(let from, let to, let control):
            let a = AIAnnotationGeometry.point(from, in: size), b = AIAnnotationGeometry.point(to, in: size)
            let c = control.map { AIAnnotationGeometry.point($0, in: size) }
            let chord = hypot(b.x - a.x, b.y - a.y)
            let approxLength = c.map { hypot($0.x - a.x, $0.y - a.y) + hypot(b.x - $0.x, b.y - $0.y) } ?? chord
            let angle: CGFloat = {
                if let c, hypot(b.x - c.x, b.y - c.y) >= 1 {
                    return atan2(b.y - c.y, b.x - c.x)
                }
                return atan2(b.y - a.y, b.x - a.x)
            }()
            let head = min(max(14, style.lineWidth * 5.5) * scale, max(8 * scale, approxLength * 0.45))
            let shaftEnd = CGPoint(x: b.x - cos(angle) * head * 0.72, y: b.y - sin(angle) * head * 0.72)
            path.move(to: a)
            if let c { path.addQuadCurve(to: shaftEnd, control: c) }
            else { path.addLine(to: shaftEnd) }
            let headPath = CGMutablePath()
            headPath.move(to: b)
            headPath.addLine(to: CGPoint(x: b.x - head * cos(angle - .pi / 7), y: b.y - head * sin(angle - .pi / 7)))
            headPath.addLine(to: CGPoint(x: b.x - head * cos(angle + .pi / 7), y: b.y - head * sin(angle + .pi / 7)))
            headPath.closeSubpath()
            arrowHead = headPath
        case .point(let point):
            let center = AIAnnotationGeometry.point(point, in: size)
            let ring = CGRect(x: center.x - 12 * scale, y: center.y - 12 * scale, width: 24 * scale, height: 24 * scale)
            path.addEllipse(in: ring)
            let dot = CGRect(x: center.x - 4 * scale, y: center.y - 4 * scale, width: 8 * scale, height: 8 * scale)
            context.addEllipse(in: dot.insetBy(dx: -1.5 * scale, dy: -1.5 * scale))
            context.setFillColor(CGColor(gray: 0, alpha: 0.5))
            context.fillPath()
            context.addEllipse(in: dot)
            context.setFillColor(color)
            context.fillPath()
            fill = path
        case .check(let point, let symbolSize):
            let center = AIAnnotationGeometry.point(point, in: size)
            let r = symbolRadius(symbolSize, in: size, scale: scale)
            let backdrop = CGMutablePath()
            let bgR = r * 1.15
            backdrop.addEllipse(in: CGRect(x: center.x - bgR, y: center.y - bgR, width: bgR * 2, height: bgR * 2))
            fill = backdrop
            path.move(to: CGPoint(x: center.x - r * 0.62, y: center.y - r * 0.02))
            path.addLine(to: CGPoint(x: center.x - r * 0.16, y: center.y - r * 0.50))
            path.addLine(to: CGPoint(x: center.x + r * 0.68, y: center.y + r * 0.48))
            strokeWidth = max(line * 1.4, r * 0.24, 3.8 * scale)
        case .cross(let point, let symbolSize):
            let center = AIAnnotationGeometry.point(point, in: size)
            let r = symbolRadius(symbolSize, in: size, scale: scale)
            let backdrop = CGMutablePath()
            let bgR = r * 1.15
            backdrop.addEllipse(in: CGRect(x: center.x - bgR, y: center.y - bgR, width: bgR * 2, height: bgR * 2))
            fill = backdrop
            let arm = r * 0.54
            path.move(to: CGPoint(x: center.x - arm, y: center.y - arm))
            path.addLine(to: CGPoint(x: center.x + arm, y: center.y + arm))
            path.move(to: CGPoint(x: center.x - arm, y: center.y + arm))
            path.addLine(to: CGPoint(x: center.x + arm, y: center.y - arm))
            strokeWidth = max(line * 1.4, r * 0.24, 3.8 * scale)
        case .text:
            return
        }
        if let fill {
            context.addPath(fill)
            let alpha: CGFloat
            switch mark.shape {
            case .check, .cross: alpha = highlighted ? 0.26 : 0.14
            default: alpha = highlighted ? 0.2 : 0.1
            }
            context.setFillColor(color.copy(alpha: alpha) ?? color)
            context.fillPath()
        }
        if highlighted { halo(path, context: context, color: color, width: strokeWidth + 12 * scale) }
        context.addPath(path)
        casing(context, width: strokeWidth + 3 * scale)
        context.strokePath()
        context.addPath(path)
        context.setStrokeColor(color)
        context.setLineWidth(strokeWidth)
        context.strokePath()
        if let arrowHead {
            // The head goes on top of the shaft so its outline doesn't cross it.
            if highlighted { halo(arrowHead, context: context, color: color, width: line + 12 * scale) }
            context.addPath(arrowHead)
            casing(context, width: 3 * scale)
            context.strokePath()
            context.addPath(arrowHead)
            context.setFillColor(color)
            context.fillPath()
        }
    }

    private static func halo(_ path: CGPath, context: CGContext, color: CGColor, width: CGFloat) {
        context.addPath(path)
        context.setStrokeColor(color.copy(alpha: 0.3) ?? color)
        context.setLineWidth(width)
        context.strokePath()
    }

    private static func textColor(on color: AIAnnotationColoring.RGB) -> CGColor {
        CGColor(gray: color.prefersDarkText ? 0 : 1, alpha: 1)
    }

    private static func drawTextNote(_ text: String, mark: AIAnnotation, in rect: CGRect, context: CGContext, style: Style, highlighted: Bool) {
        let radius = min(8 * style.scale, rect.height / 2)
        let card = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if highlighted { halo(card, context: context, color: mark.paint.cgColor, width: 10 * style.scale) }
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1.5 * style.scale), blur: 5 * style.scale, color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(card)
        context.setFillColor(mark.paint.cgColor.copy(alpha: 0.94) ?? mark.paint.cgColor)
        context.fillPath()
        context.restoreGState()
        context.addPath(card)
        context.setStrokeColor(CGColor(gray: mark.paint.prefersDarkText ? 0 : 1, alpha: highlighted ? 0.95 : 0.4))
        context.setLineWidth((highlighted ? 2 : 1) * style.scale)
        context.strokePath()

        let noteFont = font(size: 13 * style.text, weight: .medium)
        let fg = textColor(on: mark.paint)
        let padX = 10 * style.text
        let innerWidth = max(1, rect.width - 2 * padX)
        let wrapped = wrappedLines(text, font: noteFont, color: fg, maxWidth: innerWidth, lineSpacing: 2 * style.text)
        let ascent = CTFontGetAscent(noteFont)
        let descent = CTFontGetDescent(noteFont)
        let singleLineHeight = ceil(ascent + descent + CTFontGetLeading(noteFont))
        let lineSpacing = 2 * style.text
        let step = singleLineHeight + lineSpacing
        let totalTextHeight = CGFloat(wrapped.lines.count) * singleLineHeight + CGFloat(max(0, wrapped.lines.count - 1)) * lineSpacing
        var y = rect.midY + totalTextHeight / 2 - ascent
        context.saveGState()
        context.textMatrix = .identity
        for line in wrapped.lines {
            context.textPosition = CGPoint(x: rect.minX + padX, y: y)
            CTLineDraw(line, context)
            y -= step
        }
        context.restoreGState()
    }

    /// Wraps text into Core Text lines (preserving explicit newlines) within `maxWidth`.
    private static func wrappedLines(_ text: String, font: CTFont, color: CGColor = CGColor(gray: 1, alpha: 1), maxWidth: CGFloat, lineSpacing: CGFloat = 2) -> (lines: [CTLine], size: CGSize) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        let paragraphs = text.components(separatedBy: .newlines)
        var lines: [CTLine] = []
        var maxLineWidth: CGFloat = 0
        for paragraph in paragraphs {
            let trimmed = paragraph.isEmpty ? " " : paragraph
            let attributed = NSAttributedString(string: trimmed, attributes: attributes)
            let typesetter = CTTypesetterCreateWithAttributedString(attributed)
            let length = attributed.length
            var start = 0
            while start < length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(max(24, maxWidth))))
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: start, length: count))
                lines.append(line)
                maxLineWidth = max(maxLineWidth, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
                start += count
            }
        }
        let lineHeight = ceil(CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font))
        let totalHeight = CGFloat(max(1, lines.count)) * lineHeight + CGFloat(max(0, lines.count - 1)) * lineSpacing
        return (lines, CGSize(width: ceil(min(maxLineWidth, maxWidth)), height: ceil(totalHeight)))
    }

    private static func drawLabel(_ text: String, mark: AIAnnotation, in rect: CGRect, context: CGContext, style: Style) {
        let radius = rect.height / 2
        let pill = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1 * style.scale), blur: 4 * style.scale, color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(pill)
        context.setFillColor(mark.paint.cgColor)
        context.fillPath()
        context.restoreGState()
        drawText(text, font: font(size: 13 * style.text), color: textColor(on: mark.paint), in: rect.insetBy(dx: 8 * style.text, dy: 0), context: context)
    }

    private static func drawBadge(_ text: String, color: AIAnnotationColoring.RGB, in rect: CGRect, context: CGContext, style: Style) {
        let radius = rect.height / 2
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(path)
        context.setFillColor(color.cgColor)
        context.fillPath()
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
        context.setLineWidth(1.5 * style.scale)
        context.strokePath()
        drawText(text, font: font(size: 11 * style.text, weight: .bold), color: textColor(on: color), in: rect, context: context, centered: true)
    }

    /// Draws one line of text centered in `rect`, truncated with an ellipsis if it doesn't fit.
    static func drawText(_ text: String, font: CTFont, color: CGColor, in rect: CGRect, context: CGContext, centered: Bool = true) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if width > rect.width {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            if let truncated = CTLineCreateTruncatedLine(line, Double(rect.width), .end, ellipsis) { line = truncated }
        }
        let drawnWidth = min(width, rect.width)
        let ascent = CTFontGetAscent(font), descent = CTFontGetDescent(font)
        let x = centered ? rect.midX - drawnWidth / 2 : rect.minX
        let y = rect.midY - (ascent - descent) / 2
        context.saveGState()
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    // MARK: - Images

    private static func bitmap(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// Line and text scale for drawing on a captured image of a display `points` wide.
    static func imageScale(imageWidth: Int, points: CGFloat?) -> CGFloat {
        guard let points, points > 0 else { return max(1, CGFloat(imageWidth) / 1440) }
        return max(0.75, CGFloat(imageWidth) / points)
    }

    /// The captured image with the marks drawn as they appear on screen.
    static func preview(_ marks: [AIAnnotation], on image: CGImage, displayWidth: CGFloat?, markStyle: ScreenMarkStyle = ScreenMarkStyle()) -> CGImage? {
        guard let context = bitmap(width: image.width, height: image.height) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        context.draw(image, in: CGRect(origin: .zero, size: size))
        draw(marks, in: context, size: size, style: Style(scale: imageScale(imageWidth: image.width, points: displayWidth), markStyle: markStyle))
        return context.makeImage()
    }

    /// The image sent back to the model to check placement: the capture at its exact original
    /// dimensions (no added margin or offset) with the marks tagged by id, a faint 0–1000 grid,
    /// and compact upright ruler pills along the inside top and left edges.
    static func verificationImage(_ marks: [AIAnnotation], on image: CGImage, displayWidth: CGFloat?, markStyle: ScreenMarkStyle = ScreenMarkStyle()) -> CGImage? {
        let width = image.width, height = image.height
        let scale = imageScale(imageWidth: width, points: displayWidth)
        guard let context = bitmap(width: width, height: height) else { return nil }
        let imageRect = CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height))
        context.draw(image, in: imageRect)

        // Grid lines every 100 units, light and dark so they read on any background.
        for index in 1..<10 {
            let fraction = CGFloat(index) / 10
            let x = fraction * imageRect.width, y = imageRect.maxY - fraction * imageRect.height
            for (gray, offset) in [(CGFloat(0), CGFloat(0)), (CGFloat(1), CGFloat(1))] {
                context.setStrokeColor(CGColor(gray: gray, alpha: 0.22))
                context.setLineWidth(max(1, scale * 0.75))
                context.move(to: CGPoint(x: x + offset, y: imageRect.minY)); context.addLine(to: CGPoint(x: x + offset, y: imageRect.maxY))
                context.move(to: CGPoint(x: imageRect.minX, y: y - offset)); context.addLine(to: CGPoint(x: imageRect.maxX, y: y - offset))
                context.strokePath()
            }
        }
        // Rulers overlaid directly on the capture's exact bounds so coordinates never shift.
        let rulerFont = font(size: 9.5 * scale, weight: .semibold)
        let padX = 3.5 * scale
        let padY = 1.5 * scale
        let bounds = imageRect.insetBy(dx: 2 * scale, dy: 2 * scale)
        for index in 0...20 {
            let fraction = CGFloat(index) / 20
            let major = index % 2 == 0
            let tick = (major ? 8 : 4.5) * scale
            let x = fraction * imageRect.width
            let y = imageRect.maxY - fraction * imageRect.height
            for (gray, lw) in [(CGFloat(1), max(2, scale * 2)), (CGFloat(0), max(1, scale))] {
                context.setStrokeColor(CGColor(gray: gray, alpha: gray == 1 ? 0.7 : 0.85))
                context.setLineWidth(lw)
                context.move(to: CGPoint(x: x, y: imageRect.maxY)); context.addLine(to: CGPoint(x: x, y: imageRect.maxY - tick))
                context.move(to: CGPoint(x: imageRect.minX, y: y)); context.addLine(to: CGPoint(x: imageRect.minX + tick, y: y))
                context.strokePath()
            }
            if major && index > 0 && index < 20 {
                let text = String(index * 50)
                let size = textSize(text, font: rulerFont)
                let pillSize = CGSize(width: size.width + padX * 2, height: size.height + padY * 2)
                let topPill = clamp(CGRect(x: x - pillSize.width / 2, y: imageRect.maxY - tick - pillSize.height - 1 * scale,
                                           width: pillSize.width, height: pillSize.height), into: bounds)
                drawRulerPill(text, font: rulerFont, in: topPill, context: context, scale: scale)
                let leftPill = clamp(CGRect(x: imageRect.minX + tick + 2 * scale, y: y - pillSize.height / 2,
                                            width: pillSize.width, height: pillSize.height), into: bounds)
                drawRulerPill(text, font: rulerFont, in: leftPill, context: context, scale: scale)
            }
        }
        draw(marks, in: context, size: imageRect.size, style: Style(scale: scale, showIDs: true, markStyle: markStyle))
        return context.makeImage()
    }

    private static func drawRulerPill(_ text: String, font: CTFont, in rect: CGRect, context: CGContext, scale: CGFloat) {
        let radius = min(3 * scale, rect.height / 2)
        let pill = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.addPath(pill)
        context.setFillColor(CGColor(gray: 1, alpha: 0.85))
        context.fillPath()
        context.addPath(pill)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.25))
        context.setLineWidth(max(0.75, 0.75 * scale))
        context.strokePath()
        drawText(text, font: font, color: CGColor(gray: 0, alpha: 0.92), in: rect, context: context, centered: true)
    }
}
