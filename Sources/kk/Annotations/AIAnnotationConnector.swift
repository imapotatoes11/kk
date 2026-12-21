import AppKit
import CoreGraphics
import QuartzCore

/// A curved arrow linking a hovered text snippet inside kk to a screen annotation.
/// Coordinates are in global AppKit screen space (points, bottom-left origin).
struct AIAnnotationConnectorArrow: Equatable, Sendable {
    let markID: String
    let start: CGPoint
    let control1: CGPoint
    let control2: CGPoint
    let end: CGPoint
    let color: AIAnnotationColoring.RGB

    /// Conservative bounding rect covering the curve, arrowhead, origin dot, and casing.
    var boundingRect: CGRect {
        let xs = [start.x, control1.x, control2.x, end.x]
        let ys = [start.y, control1.y, control2.y, end.y]
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY).insetBy(dx: -24, dy: -24)
    }
}

enum AIAnnotationConnectorGeometry {
    /// Builds a curved connector arrow from a hovered text snippet's screen rect to a screen mark.
    static func arrow(
        from sourceRect: CGRect,
        to mark: AIAnnotation,
        displayFrame: CGRect,
        markStyle: ScreenMarkStyle = ScreenMarkStyle()
    ) -> AIAnnotationConnectorArrow? {
        guard !sourceRect.isEmpty, !displayFrame.isEmpty else { return nil }

        let targetLocal = AIAnnotationRenderer.shapeRect(mark, size: displayFrame.size, scale: 1)
        let targetScreen = AIAnnotationGeometry.screenRect(targetLocal, display: displayFrame)
        let targetCenter: CGPoint = {
            switch mark.shape {
            case .arrow(_, let to, _):
                let tip = AIAnnotationGeometry.point(to, in: displayFrame.size)
                return CGPoint(x: displayFrame.minX + tip.x, y: displayFrame.minY + tip.y)
            case .point(let p), .check(let p, _), .cross(let p, _), .text(let p, _):
                let center = AIAnnotationGeometry.point(p, in: displayFrame.size)
                return CGPoint(x: displayFrame.minX + center.x, y: displayFrame.minY + center.y)
            case .box, .ellipse:
                return CGPoint(x: targetScreen.midX, y: targetScreen.midY)
            }
        }()

        let dx = targetCenter.x - sourceRect.midX
        let dy = targetCenter.y - sourceRect.midY
        let horizontal = abs(dx) >= max(sourceRect.width * 0.3, 24)

        let start: CGPoint
        let departureDir: CGPoint
        if horizontal {
            if dx >= 0 {
                start = CGPoint(x: sourceRect.maxX + 4, y: sourceRect.midY)
                departureDir = CGPoint(x: 1, y: 0)
            } else {
                start = CGPoint(x: sourceRect.minX - 4, y: sourceRect.midY)
                departureDir = CGPoint(x: -1, y: 0)
            }
        } else {
            if dy >= 0 {
                start = CGPoint(x: sourceRect.midX, y: sourceRect.maxY + 3)
                departureDir = CGPoint(x: 0, y: 1)
            } else {
                start = CGPoint(x: sourceRect.midX, y: sourceRect.minY - 3)
                departureDir = CGPoint(x: 0, y: -1)
            }
        }

        let end = targetEndpoint(for: mark, targetScreen: targetScreen, targetCenter: targetCenter, from: start, lineWidth: markStyle.lineWidth)
        let distance = hypot(end.x - start.x, end.y - start.y)
        guard distance >= 12 else { return nil }

        let handle1 = min(150, max(36, distance * 0.38))
        let handle2 = min(130, max(32, distance * 0.32))

        // Gentle horizontal/vertical departure from the text snippet with a subtle organic arc.
        let arcLift: CGFloat = horizontal
            ? (abs(end.y - start.y) < 40 ? min(32, max(16, distance * 0.08)) : 0)
            : 0
        let control1 = CGPoint(
            x: start.x + departureDir.x * handle1,
            y: start.y + departureDir.y * handle1 + arcLift
        )

        let approachVec = CGPoint(x: end.x - targetCenter.x, y: end.y - targetCenter.y)
        let approachLen = hypot(approachVec.x, approachVec.y)
        let control2: CGPoint
        if approachLen > 1 {
            let nx = approachVec.x / approachLen
            let ny = approachVec.y / approachLen
            let backX = control1.x - end.x
            let backY = control1.y - end.y
            let backLen = max(1, hypot(backX, backY))
            let bx = backX / backLen
            let by = backY / backLen
            let mixX = nx * 0.6 + bx * 0.4
            let mixY = ny * 0.6 + by * 0.4
            let mixLen = max(0.001, hypot(mixX, mixY))
            control2 = CGPoint(x: end.x + (mixX / mixLen) * handle2, y: end.y + (mixY / mixLen) * handle2 + arcLift * 0.5)
        } else {
            let dirX = (start.x - end.x) / distance
            let dirY = (start.y - end.y) / distance
            control2 = CGPoint(x: end.x + dirX * handle2, y: end.y + dirY * handle2 + arcLift * 0.5)
        }

        return AIAnnotationConnectorArrow(
            markID: mark.id,
            start: start,
            control1: control1,
            control2: control2,
            end: end,
            color: mark.paint
        )
    }

    private static func targetEndpoint(
        for mark: AIAnnotation,
        targetScreen: CGRect,
        targetCenter: CGPoint,
        from start: CGPoint,
        lineWidth: CGFloat
    ) -> CGPoint {
        let padding = max(5, lineWidth + 3)
        let vx = start.x - targetCenter.x
        let vy = start.y - targetCenter.y
        let length = hypot(vx, vy)
        guard length > 0.001 else { return targetCenter }
        let ux = vx / length
        let uy = vy / length

        switch mark.shape {
        case .box:
            let expanded = targetScreen.insetBy(dx: -padding, dy: -padding)
            let halfW = max(1, expanded.width / 2)
            let halfH = max(1, expanded.height / 2)
            let tx = abs(ux) > 0.0001 ? halfW / abs(ux) : .greatestFiniteMagnitude
            let ty = abs(uy) > 0.0001 ? halfH / abs(uy) : .greatestFiniteMagnitude
            let t = min(tx, ty)
            return CGPoint(x: targetCenter.x + ux * t, y: targetCenter.y + uy * t)
        case .ellipse:
            let expanded = targetScreen.insetBy(dx: -padding, dy: -padding)
            let rx = max(1, expanded.width / 2)
            let ry = max(1, expanded.height / 2)
            let denom = hypot(ux / rx, uy / ry)
            let t = denom > 0.0001 ? 1 / denom : 0
            return CGPoint(x: targetCenter.x + ux * t, y: targetCenter.y + uy * t)
        case .point:
            let radius = 14 + padding
            return CGPoint(x: targetCenter.x + ux * radius, y: targetCenter.y + uy * radius)
        case .check, .cross:
            let radius = max(14, targetScreen.width / 2) + padding
            return CGPoint(x: targetCenter.x + ux * radius, y: targetCenter.y + uy * radius)
        case .text:
            let expanded = targetScreen.insetBy(dx: -padding, dy: -padding)
            let halfW = max(1, expanded.width / 2)
            let halfH = max(1, expanded.height / 2)
            let tx = abs(ux) > 0.0001 ? halfW / abs(ux) : .greatestFiniteMagnitude
            let ty = abs(uy) > 0.0001 ? halfH / abs(uy) : .greatestFiniteMagnitude
            let t = min(tx, ty)
            return CGPoint(x: targetCenter.x + ux * t, y: targetCenter.y + uy * t)
        case .arrow:
            return CGPoint(x: targetCenter.x + ux * (padding + 2), y: targetCenter.y + uy * (padding + 2))
        }
    }
}

enum AIAnnotationConnectorAnimation {
    static let drawDuration: CFTimeInterval = 0.34
    static var drawTimingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.16, 1.0, 0.3, 1.0)
    }
    static let arrowStagger: CFTimeInterval = 0.035
    static let maxStaggerIndex = 4
    static let headDelay: CFTimeInterval = 0.15
    static let headFadeDuration: CFTimeInterval = 0.11
    static let dotFadeDuration: CFTimeInterval = 0.10
    static let shaftFadeDuration: CFTimeInterval = 0.06
    static let headSpringMass: CGFloat = 0.7
    static let headSpringStiffness: CGFloat = 440
    static let headSpringDamping: CGFloat = 26
    static let headSpringInitialVelocity: CGFloat = 2.0
    static let dotSpringMass: CGFloat = 0.65
    static let dotSpringStiffness: CGFloat = 520
    static let dotSpringDamping: CGFloat = 28
    static let dotSpringInitialVelocity: CGFloat = 1.5

    static func staggerDelay(for index: Int) -> CFTimeInterval {
        arrowStagger * Double(min(max(0, index), maxStaggerIndex))
    }

    static func makeHeadScaleAnimation(beginTime: CFTimeInterval) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: "transform.scale")
        animation.fromValue = 0.35
        animation.toValue = 1.0
        animation.mass = headSpringMass
        animation.stiffness = headSpringStiffness
        animation.damping = headSpringDamping
        animation.initialVelocity = headSpringInitialVelocity
        animation.beginTime = beginTime
        animation.fillMode = .backwards
        animation.duration = animation.settlingDuration
        return animation
    }

    static func makeDotScaleAnimation(beginTime: CFTimeInterval) -> CASpringAnimation {
        let animation = CASpringAnimation(keyPath: "transform.scale")
        animation.fromValue = 0.35
        animation.toValue = 1.0
        animation.mass = dotSpringMass
        animation.stiffness = dotSpringStiffness
        animation.damping = dotSpringDamping
        animation.initialVelocity = dotSpringInitialVelocity
        animation.beginTime = beginTime
        animation.fillMode = .backwards
        animation.duration = animation.settlingDuration
        return animation
    }

    static func makeStrokeDrawAnimation(beginTime: CFTimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "strokeEnd")
        animation.fromValue = 0.0
        animation.toValue = 1.0
        animation.duration = drawDuration
        animation.timingFunction = drawTimingFunction
        animation.beginTime = beginTime
        animation.fillMode = .backwards
        return animation
    }

    static func makeFadeInAnimation(beginTime: CFTimeInterval, duration: CFTimeInterval) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0.0
        animation.toValue = 1.0
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.beginTime = beginTime
        animation.fillMode = .backwards
        return animation
    }
}

enum AIAnnotationConnectorRenderer {
    struct PathGeometry {
        let start: CGPoint
        let shaftEnd: CGPoint
        let end: CGPoint
        let strokeWidth: CGFloat
        let dotRadius: CGFloat
        let shaft: CGPath
        /// Arrowhead path in view coordinates.
        let head: CGPath
        /// Arrowhead path translated so `shaftEnd` is at `(0, 0)`, suitable for scaling around `shaftEnd`.
        let localHead: CGPath
    }

    static func geometry(
        for arrow: AIAnnotationConnectorArrow,
        origin: CGPoint,
        lineWidth: CGFloat = 2.75
    ) -> PathGeometry {
        let strokeWidth = min(4.0, max(2.25, lineWidth))
        let headLength = max(12, strokeWidth * 4.5)

        let start = CGPoint(x: arrow.start.x - origin.x, y: arrow.start.y - origin.y)
        let c1 = CGPoint(x: arrow.control1.x - origin.x, y: arrow.control1.y - origin.y)
        let c2 = CGPoint(x: arrow.control2.x - origin.x, y: arrow.control2.y - origin.y)
        let end = CGPoint(x: arrow.end.x - origin.x, y: arrow.end.y - origin.y)

        let angle = atan2(end.y - c2.y, end.x - c2.x)
        // Pull the curve endpoint back slightly so the rounded shaft meets the arrowhead cleanly.
        let shaftEnd = CGPoint(x: end.x - cos(angle) * headLength * 0.65, y: end.y - sin(angle) * headLength * 0.65)

        let shaft = CGMutablePath()
        shaft.move(to: start)
        shaft.addCurve(to: shaftEnd, control1: c1, control2: c2)

        let wing1 = CGPoint(x: end.x - headLength * cos(angle - .pi / 7), y: end.y - headLength * sin(angle - .pi / 7))
        let wing2 = CGPoint(x: end.x - headLength * cos(angle + .pi / 7), y: end.y - headLength * sin(angle + .pi / 7))

        let head = CGMutablePath()
        head.move(to: end)
        head.addLine(to: wing1)
        head.addLine(to: wing2)
        head.closeSubpath()

        let localHead = CGMutablePath()
        localHead.move(to: CGPoint(x: end.x - shaftEnd.x, y: end.y - shaftEnd.y))
        localHead.addLine(to: CGPoint(x: wing1.x - shaftEnd.x, y: wing1.y - shaftEnd.y))
        localHead.addLine(to: CGPoint(x: wing2.x - shaftEnd.x, y: wing2.y - shaftEnd.y))
        localHead.closeSubpath()

        return PathGeometry(
            start: start,
            shaftEnd: shaftEnd,
            end: end,
            strokeWidth: strokeWidth,
            dotRadius: 3.5,
            shaft: shaft,
            head: head,
            localHead: localHead
        )
    }

    static func draw(
        _ arrows: [AIAnnotationConnectorArrow],
        in context: CGContext,
        origin: CGPoint,
        lineWidth: CGFloat = 2.75
    ) {
        guard !arrows.isEmpty else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.setLineCap(.round)
        context.setLineJoin(.round)

        for arrow in arrows {
            let geom = geometry(for: arrow, origin: origin, lineWidth: lineWidth)
            let color = arrow.color.cgColor
            let dotRect = CGRect(x: geom.start.x - geom.dotRadius, y: geom.start.y - geom.dotRadius, width: geom.dotRadius * 2, height: geom.dotRadius * 2)

            // Soft outer casing for contrast over both kk's window and any desktop background.
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: CGColor(gray: 0, alpha: 0.28))
            context.addPath(geom.shaft)
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.42))
            context.setLineWidth(geom.strokeWidth + 2.5)
            context.strokePath()
            context.restoreGState()

            // Colored curve shaft.
            context.addPath(geom.shaft)
            context.setStrokeColor(color)
            context.setLineWidth(geom.strokeWidth)
            context.strokePath()

            // Origin dot at the hovered text snippet edge.
            context.addEllipse(in: dotRect.insetBy(dx: -1.25, dy: -1.25))
            context.setFillColor(CGColor(gray: 1, alpha: 0.92))
            context.fillPath()
            context.addEllipse(in: dotRect)
            context.setFillColor(color)
            context.fillPath()

            // Arrowhead casing + fill.
            context.addPath(geom.head)
            context.setStrokeColor(CGColor(gray: 0, alpha: 0.42))
            context.setLineWidth(2.5)
            context.strokePath()
            context.addPath(geom.head)
            context.setFillColor(color)
            context.fillPath()
        }
    }
}

final class AIAnnotationConnectorOverlayView: NSView {
    var arrows: [AIAnnotationConnectorArrow] = [] {
        didSet {
            if !isBatchUpdating && oldValue != arrows {
                rebuildArrowLayers(animated: false)
            }
        }
    }
    var screenOrigin: CGPoint = .zero {
        didSet {
            if !isBatchUpdating && oldValue != screenOrigin && !arrows.isEmpty {
                rebuildArrowLayers(animated: false)
            }
        }
    }
    var lineWidth: CGFloat = 2.75 {
        didSet {
            if !isBatchUpdating && oldValue != lineWidth && !arrows.isEmpty {
                rebuildArrowLayers(animated: false)
            }
        }
    }

    private var isBatchUpdating = false
    private(set) var arrowLayers: [CALayer] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        layer?.masksToBounds = false
    }

    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateContentsScale()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateContentsScale()
    }

    func setArrows(_ newArrows: [AIAnnotationConnectorArrow], origin: CGPoint, lineWidth newLineWidth: CGFloat, animated: Bool) {
        let changed = arrows != newArrows || screenOrigin != origin || lineWidth != newLineWidth
        guard changed || animated else { return }
        isBatchUpdating = true
        arrows = newArrows
        screenOrigin = origin
        lineWidth = newLineWidth
        isBatchUpdating = false
        rebuildArrowLayers(animated: animated)
    }

    private func updateContentsScale() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        layer?.contentsScale = scale
        for container in arrowLayers {
            applyContentsScale(scale, recursivelyTo: container)
        }
    }

    private func applyContentsScale(_ scale: CGFloat, recursivelyTo layer: CALayer) {
        layer.contentsScale = scale
        if let sublayers = layer.sublayers {
            for sub in sublayers {
                applyContentsScale(scale, recursivelyTo: sub)
            }
        }
    }

    private func rebuildArrowLayers(animated: Bool) {
        wantsLayer = true
        guard let rootLayer = layer else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for existing in arrowLayers {
            existing.removeFromSuperlayer()
        }
        arrowLayers.removeAll(keepingCapacity: true)

        let baseTime = rootLayer.convertTime(CACurrentMediaTime(), from: nil)
        for (index, arrow) in arrows.enumerated() {
            let geom = AIAnnotationConnectorRenderer.geometry(for: arrow, origin: screenOrigin, lineWidth: lineWidth)
            let color = arrow.color.cgColor

            let container = CALayer()
            container.masksToBounds = false

            // 1. Soft outer casing for contrast over both kk's window and any desktop background.
            let casingLayer = CAShapeLayer()
            casingLayer.path = geom.shaft
            casingLayer.fillColor = nil
            casingLayer.strokeColor = CGColor(gray: 0, alpha: 0.42)
            casingLayer.lineWidth = geom.strokeWidth + 2.5
            casingLayer.lineCap = .round
            casingLayer.lineJoin = .round
            casingLayer.strokeStart = 0
            casingLayer.strokeEnd = 1
            casingLayer.shadowOffset = CGSize(width: 0, height: -1)
            casingLayer.shadowRadius = 3
            casingLayer.shadowColor = CGColor(gray: 0, alpha: 1)
            casingLayer.shadowOpacity = 0.28
            container.addSublayer(casingLayer)

            // 2. Colored curve shaft.
            let shaftLayer = CAShapeLayer()
            shaftLayer.path = geom.shaft
            shaftLayer.fillColor = nil
            shaftLayer.strokeColor = color
            shaftLayer.lineWidth = geom.strokeWidth
            shaftLayer.lineCap = .round
            shaftLayer.lineJoin = .round
            shaftLayer.strokeStart = 0
            shaftLayer.strokeEnd = 1
            container.addSublayer(shaftLayer)

            // 3. Origin dot at the hovered text snippet edge.
            let dotContainer = CALayer()
            dotContainer.bounds = .zero
            dotContainer.anchorPoint = .zero
            dotContainer.position = geom.start
            dotContainer.masksToBounds = false

            let haloRadius = geom.dotRadius + 1.25
            let haloLayer = CAShapeLayer()
            haloLayer.path = CGPath(ellipseIn: CGRect(x: -haloRadius, y: -haloRadius, width: haloRadius * 2, height: haloRadius * 2), transform: nil)
            haloLayer.fillColor = CGColor(gray: 1, alpha: 0.92)
            dotContainer.addSublayer(haloLayer)

            let dotLayer = CAShapeLayer()
            dotLayer.path = CGPath(ellipseIn: CGRect(x: -geom.dotRadius, y: -geom.dotRadius, width: geom.dotRadius * 2, height: geom.dotRadius * 2), transform: nil)
            dotLayer.fillColor = color
            dotContainer.addSublayer(dotLayer)
            container.addSublayer(dotContainer)

            // 4. Arrowhead casing + fill, anchored at shaftEnd so it blooms forward from the drawn stroke.
            let headLayer = CAShapeLayer()
            headLayer.bounds = .zero
            headLayer.anchorPoint = .zero
            headLayer.position = geom.shaftEnd
            headLayer.masksToBounds = false
            headLayer.path = geom.localHead
            headLayer.fillColor = color
            headLayer.strokeColor = CGColor(gray: 0, alpha: 0.42)
            headLayer.lineWidth = 2.5
            headLayer.lineJoin = .round
            container.addSublayer(headLayer)

            applyContentsScale(scale, recursivelyTo: container)
            rootLayer.addSublayer(container)
            arrowLayers.append(container)

            if animated {
                let startTime = baseTime + AIAnnotationConnectorAnimation.staggerDelay(for: index)

                let casingDraw = AIAnnotationConnectorAnimation.makeStrokeDrawAnimation(beginTime: startTime)
                let casingFade = AIAnnotationConnectorAnimation.makeFadeInAnimation(beginTime: startTime, duration: AIAnnotationConnectorAnimation.shaftFadeDuration)
                casingLayer.add(casingDraw, forKey: "drawStroke")
                casingLayer.add(casingFade, forKey: "fadeIn")

                let shaftDraw = AIAnnotationConnectorAnimation.makeStrokeDrawAnimation(beginTime: startTime)
                let shaftFade = AIAnnotationConnectorAnimation.makeFadeInAnimation(beginTime: startTime, duration: AIAnnotationConnectorAnimation.shaftFadeDuration)
                shaftLayer.add(shaftDraw, forKey: "drawStroke")
                shaftLayer.add(shaftFade, forKey: "fadeIn")

                let dotScale = AIAnnotationConnectorAnimation.makeDotScaleAnimation(beginTime: startTime)
                let dotFade = AIAnnotationConnectorAnimation.makeFadeInAnimation(beginTime: startTime, duration: AIAnnotationConnectorAnimation.dotFadeDuration)
                dotContainer.add(dotScale, forKey: "scaleIn")
                dotContainer.add(dotFade, forKey: "fadeIn")

                let headBegin = startTime + AIAnnotationConnectorAnimation.headDelay
                let headScale = AIAnnotationConnectorAnimation.makeHeadScaleAnimation(beginTime: headBegin)
                let headFade = AIAnnotationConnectorAnimation.makeFadeInAnimation(beginTime: headBegin, duration: AIAnnotationConnectorAnimation.headFadeDuration)
                headLayer.add(headScale, forKey: "scaleIn")
                headLayer.add(headFade, forKey: "fadeIn")
            }
        }
        CATransaction.commit()
    }
}
