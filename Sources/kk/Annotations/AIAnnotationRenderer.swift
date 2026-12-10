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
        for mark in marks {
            layout.shapes[mark.id] = shapeRect(mark, size: size, scale: style.scale)
        }
        var placed: [CGRect] = []
        for mark in marks {
            guard let shape = layout.shapes[mark.id] else { continue }
            let badgeSize = 22 * style.text
            if mark.step != nil || style.showIDs {
                let corner: CGPoint
                switch mark.shape {
                case .arrow(let from, _):
                    let tail = AIAnnotationGeometry.point(from, in: size)
                    corner = CGPoint(x: tail.x - badgeSize / 2, y: tail.y - badgeSize / 2)
                case .point:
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
            guard let label = mark.label else { continue }
            let text = textSize(label, font: labelFont)
            let pill = CGSize(width: min(text.width + 16 * style.text, bounds.width), height: text.height + 8 * style.text)
            let gap = 6 * style.scale
            var anchor = shape
            if case .arrow(let from, _) = mark.shape {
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
        case .arrow(let from, let to):
            let a = AIAnnotationGeometry.point(from, in: size), b = AIAnnotationGeometry.point(to, in: size)
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        case .point(let point):
            let center = AIAnnotationGeometry.point(point, in: size)
            let radius = 16 * scale
            return CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        }
    }

    /// Canvas areas a mark visibly occupies, for keeping kk's window out of the way. Arrows are
    /// covered by small boxes along the shaft rather than their whole diagonal bounding box.
    static func footprints(_ marks: [AIAnnotation], size: CGSize, style: Style = Style()) -> [CGRect] {
        let layout = layout(marks, size: size, style: style)
        var rects: [CGRect] = []
        for mark in marks {
            switch mark.shape {
            case .arrow(let from, let to):
                let a = AIAnnotationGeometry.point(from, in: size), b = AIAnnotationGeometry.point(to, in: size)
                let length = hypot(b.x - a.x, b.y - a.y)
                let steps = max(1, Int(length / (24 * style.scale)))
                for index in 0...steps {
                    let t = CGFloat(index) / CGFloat(steps)
                    let point = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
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
            drawShape(mark, in: context, size: size, style: style)
        }
        for mark in marks {
            if let rect = layout.labels[mark.id], let label = mark.label { drawLabel(label, mark: mark, in: rect, context: context, style: style) }
            if let rect = layout.badges[mark.id] {
                let text = style.showIDs ? "#\(mark.id)" : (mark.step.map(String.init) ?? "")
                drawBadge(text, color: mark.color, in: rect, context: context, style: style)
            }
        }
    }

    private static func casing(_ context: CGContext, width: CGFloat) {
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.5))
        context.setLineWidth(width)
    }

    private static func drawShape(_ mark: AIAnnotation, in context: CGContext, size: CGSize, style: Style) {
        let scale = style.scale
        let line = style.lineWidth * scale
        let color = mark.color.cgColor
        let highlighted = style.highlighted.contains(mark.id)
        let path = CGMutablePath()
        var fill: CGPath?
        var arrowHead: CGPath?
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
        case .arrow(let from, let to):
            let a = AIAnnotationGeometry.point(from, in: size), b = AIAnnotationGeometry.point(to, in: size)
            let angle = atan2(b.y - a.y, b.x - a.x)
            let head = min(max(14, style.lineWidth * 5.5) * scale, hypot(b.x - a.x, b.y - a.y) * 0.5)
            let shaftEnd = CGPoint(x: b.x - cos(angle) * head * 0.8, y: b.y - sin(angle) * head * 0.8)
            path.move(to: a)
            path.addLine(to: shaftEnd)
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
        }
        if let fill {
            context.addPath(fill)
            context.setFillColor(mark.color.cgColor.copy(alpha: highlighted ? 0.2 : 0.1) ?? color)
            context.fillPath()
        }
        if highlighted { halo(path, context: context, color: color, width: line + 12 * scale) }
        context.addPath(path)
        casing(context, width: line + 3 * scale)
        context.strokePath()
        context.addPath(path)
        context.setStrokeColor(color)
        context.setLineWidth(line)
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

    private static func textColor(on color: AnnotationColor) -> CGColor {
        switch color {
        case .yellow, .white, .green, .orange: CGColor(gray: 0, alpha: 1)
        default: CGColor(gray: 1, alpha: 1)
        }
    }

    private static func drawLabel(_ text: String, mark: AIAnnotation, in rect: CGRect, context: CGContext, style: Style) {
        let radius = rect.height / 2
        let pill = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -1 * style.scale), blur: 4 * style.scale, color: CGColor(gray: 0, alpha: 0.35))
        context.addPath(pill)
        context.setFillColor(mark.color.cgColor)
        context.fillPath()
        context.restoreGState()
        drawText(text, font: font(size: 13 * style.text), color: textColor(on: mark.color), in: rect.insetBy(dx: 8 * style.text, dy: 0), context: context)
    }

    private static func drawBadge(_ text: String, color: AnnotationColor, in rect: CGRect, context: CGContext, style: Style) {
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

    /// The image sent back to the model to check placement: the capture with the marks, each
    /// tagged with its id, plus 0–1000 rulers in a margin and a faint grid, so the model can
    /// measure how far a mark is off.
    static func verificationImage(_ marks: [AIAnnotation], on image: CGImage, displayWidth: CGFloat?, markStyle: ScreenMarkStyle = ScreenMarkStyle()) -> CGImage? {
        let width = image.width, height = image.height
        let scale = imageScale(imageWidth: width, points: displayWidth)
        let margin = Int((26 * scale).rounded())
        guard let context = bitmap(width: width + margin, height: height + margin) else { return nil }
        let imageRect = CGRect(x: CGFloat(margin), y: 0, width: CGFloat(width), height: CGFloat(height))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width + margin, height: height + margin))
        context.draw(image, in: imageRect)

        // Grid lines every 100 units, light and dark so they read on any background.
        for index in 1..<10 {
            let fraction = CGFloat(index) / 10
            let x = imageRect.minX + fraction * imageRect.width, y = imageRect.maxY - fraction * imageRect.height
            for (gray, offset) in [(CGFloat(0), CGFloat(0)), (CGFloat(1), CGFloat(1))] {
                context.setStrokeColor(CGColor(gray: gray, alpha: 0.22))
                context.setLineWidth(max(1, scale * 0.75))
                context.move(to: CGPoint(x: x + offset, y: imageRect.minY)); context.addLine(to: CGPoint(x: x + offset, y: imageRect.maxY))
                context.move(to: CGPoint(x: imageRect.minX, y: y - offset)); context.addLine(to: CGPoint(x: imageRect.maxX, y: y - offset))
                context.strokePath()
            }
        }
        // Rulers: ticks every 50 units, labels every 100.
        let rulerFont = font(size: 10 * scale, weight: .medium)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.75))
        context.setLineWidth(max(1, scale))
        for index in 0...20 {
            let fraction = CGFloat(index) / 20
            let major = index % 2 == 0
            let tick = CGFloat(margin) * (major ? 0.35 : 0.2)
            let x = imageRect.minX + fraction * imageRect.width
            context.move(to: CGPoint(x: x, y: imageRect.maxY)); context.addLine(to: CGPoint(x: x, y: imageRect.maxY + tick))
            let y = imageRect.maxY - fraction * imageRect.height
            context.move(to: CGPoint(x: CGFloat(margin), y: y)); context.addLine(to: CGPoint(x: CGFloat(margin) - tick, y: y))
            context.strokePath()
            if major {
                let text = String(index * 50)
                let size = textSize(text, font: rulerFont)
                let topX = min(max(x, imageRect.minX + size.width / 2 + 2), imageRect.maxX - size.width / 2 - 2)
                drawText(text, font: rulerFont, color: CGColor(gray: 0, alpha: 1),
                         in: CGRect(x: topX - size.width / 2, y: imageRect.maxY + CGFloat(margin) * 0.38, width: size.width, height: CGFloat(margin) * 0.6), context: context, centered: true)
                if index > 0 && index < 20 {
                    context.saveGState()
                    context.translateBy(x: CGFloat(margin) * 0.32, y: y)
                    context.rotate(by: .pi / 2)
                    drawText(text, font: rulerFont, color: CGColor(gray: 0, alpha: 1),
                             in: CGRect(x: -size.width / 2, y: -CGFloat(margin) * 0.3, width: size.width, height: CGFloat(margin) * 0.6), context: context, centered: true)
                    context.restoreGState()
                }
            }
        }
        context.saveGState()
        context.translateBy(x: imageRect.minX, y: 0)
        draw(marks, in: context, size: imageRect.size, style: Style(scale: scale, showIDs: true, markStyle: markStyle))
        context.restoreGState()
        return context.makeImage()
    }
}
