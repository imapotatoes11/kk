import CoreGraphics

/// Finds where kk's window can go so it doesn't cover the model's screen marks.
enum PanelDodging {
    static let step: CGFloat = 12
    /// Space kept between kk's window and a mark.
    static let clearance: CGFloat = 12

    struct Result: Equatable {
        let frame: CGRect
        /// The covered area of marks, in square points; zero when every mark is visible.
        let overlap: CGFloat
    }

    static func overlap(_ frame: CGRect, _ rects: [CGRect]) -> CGFloat {
        rects.reduce(0) { total, rect in
            let shared = frame.intersection(rect)
            return shared.isNull ? total : total + shared.width * shared.height
        }
    }

    /// The frame nearest `current` that covers no marks, trying the current size first and then
    /// shorter and narrower sizes down to `minimum`. When nothing is clear, the spot covering the
    /// least of the marks.
    static func frame(current: CGRect, bounds: CGRect, avoiding marks: [CGRect], minimum: CGSize) -> Result {
        let rects = marks.map { $0.insetBy(dx: -clearance, dy: -clearance) }.filter { $0.intersects(bounds) }
        guard overlap(current, rects) > 0 else { return Result(frame: current, overlap: 0) }
        let minimumWidth = min(minimum.width, current.width), minimumHeight = min(minimum.height, current.height)
        var sizes: [CGSize] = []
        for width in [current.width, max(minimumWidth, current.width * 0.8)] {
            for height in [current.height, max(minimumHeight, current.height * 0.7), minimumHeight] {
                let size = CGSize(width: min(width, bounds.width), height: min(height, bounds.height))
                if !sizes.contains(size) { sizes.append(size) }
            }
        }
        let center = CGPoint(x: current.midX, y: current.midY)
        var fallback: (overlap: CGFloat, distance: CGFloat, frame: CGRect)?
        for size in sizes {
            var best: (distance: CGFloat, frame: CGRect)?
            for y in positions(from: bounds.minY, to: bounds.maxY - size.height) {
                for x in positions(from: bounds.minX, to: bounds.maxX - size.width) {
                    let frame = CGRect(x: x, y: y, width: size.width, height: size.height)
                    let covered = overlap(frame, rects)
                    let distance = hypot(frame.midX - center.x, frame.midY - center.y)
                    if covered == 0 {
                        if best.map({ distance < $0.distance }) ?? true { best = (distance, frame) }
                    } else if fallback.map({ covered < $0.overlap - 0.5 || (abs(covered - $0.overlap) <= 0.5 && distance < $0.distance) }) ?? true {
                        fallback = (covered, distance, frame)
                    }
                }
            }
            if let best { return Result(frame: best.frame, overlap: 0) }
        }
        let currentOverlap = overlap(current, rects)
        guard let fallback, fallback.overlap < currentOverlap else { return Result(frame: current, overlap: currentOverlap) }
        return Result(frame: fallback.frame, overlap: fallback.overlap)
    }

    private static func positions(from start: CGFloat, to end: CGFloat) -> [CGFloat] {
        guard end > start else { return [start] }
        var values = Array(stride(from: start, through: end, by: step))
        if let last = values.last, end - last > 0.5 { values.append(end) }
        return values
    }
}
