import CoreGraphics
import Foundation

struct PlacementCandidate: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case original
        case leftSidebarTop
        case leftSidebarBottom
        case rightSidebarTop
        case rightSidebarBottom
        case topCenter
        case bottomCenter
        case quietAlternate
    }

    let id: String
    /// Global AppKit screen coordinates (bottom-left origin).
    let rect: CGRect
    let kind: Kind
    let isOriginal: Bool
    let regionDescription: String
    let blankFraction: Double
    let protectedOverlapFraction: Double
}

struct PlacementCandidateSet: Equatable, Sendable {
    let original: CGRect
    let region: CGRect
    let screenFrame: CGRect
    let visibleFrame: CGRect
    let protectedRect: CGRect?
    let candidates: [PlacementCandidate]
}

enum PlacementCandidateGenerator {
    static let maxCandidates = 6
    static let minCandidates = 4

    /// Builds 4–6 meaningfully distinct candidate rectangles in global AppKit screen coordinates.
    /// Always preserves the exact `original` rectangle produced by `BlankSpaceFinder`.
    static func candidates(
        original: CGRect,
        map: BlankMap,
        region: CGRect,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        avoidedWindow: CGRect? = nil,
        protectedRect: CGRect? = nil
    ) -> PlacementCandidateSet {
        let bounds = clampedArea(region: region, mapBounds: map.bounds, visibleFrame: visibleFrame)
        let size = CGSize(width: min(original.width, bounds.width), height: min(original.height, bounds.height))

        func clamp(_ rect: CGRect) -> CGRect {
            var result = CGRect(origin: rect.origin, size: size)
            result.origin.x = min(max(result.origin.x, bounds.minX), max(bounds.minX, bounds.maxX - size.width))
            result.origin.y = min(max(result.origin.y, bounds.minY), max(bounds.minY, bounds.maxY - size.height))
            return result
        }

        func makeCandidate(id: String, rect: CGRect, kind: PlacementCandidate.Kind, isOriginal: Bool = false) -> PlacementCandidate {
            let clamped = isOriginal ? original : clamp(rect)
            return PlacementCandidate(
                id: id,
                rect: clamped,
                kind: kind,
                isOriginal: isOriginal,
                regionDescription: describe(clamped, in: visibleFrame),
                blankFraction: map.blankFraction(clamped),
                protectedOverlapFraction: overlapFraction(clamped, with: protectedRect)
            )
        }

        let originalCandidate = makeCandidate(id: "original", rect: original, kind: .original, isOriginal: true)
        var picked: [PlacementCandidate] = [originalCandidate]

        // Plausible sidebar and edge anchors deliberately ignore quietness so busy sidebars stay selectable.
        let anchors: [(String, PlacementCandidate.Kind, CGPoint)] = [
            ("left-sidebar-top", .leftSidebarTop, CGPoint(x: bounds.minX, y: bounds.maxY - size.height)),
            ("right-sidebar-top", .rightSidebarTop, CGPoint(x: bounds.maxX - size.width, y: bounds.maxY - size.height)),
            ("left-sidebar-bottom", .leftSidebarBottom, CGPoint(x: bounds.minX, y: bounds.minY)),
            ("right-sidebar-bottom", .rightSidebarBottom, CGPoint(x: bounds.maxX - size.width, y: bounds.minY)),
            ("top-center", .topCenter, CGPoint(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height)),
            ("bottom-center", .bottomCenter, CGPoint(x: bounds.midX - size.width / 2, y: bounds.minY)),
        ]

        // Prefer anchors that stay clear of any reliably known protected editor/caret rect.
        let anchorCandidates = anchors.map { id, kind, origin in
            makeCandidate(id: id, rect: CGRect(origin: origin, size: size), kind: kind)
        }
        let sortedAnchors = anchorCandidates.sorted { lhs, rhs in
            if abs(lhs.protectedOverlapFraction - rhs.protectedOverlapFraction) > 0.05 {
                return lhs.protectedOverlapFraction < rhs.protectedOverlapFraction
            }
            // Prefer sidebar edges before top/bottom centers when protected overlap is comparable.
            let lSide = isSidebar(lhs.kind), rSide = isSidebar(rhs.kind)
            if lSide != rSide { return lSide }
            return false
        }

        for candidate in sortedAnchors {
            guard picked.count < maxCandidates else { break }
            if let protectedRect, candidate.protectedOverlapFraction > 0.15,
               anchorCandidates.contains(where: { $0.protectedOverlapFraction <= 0.05 && !overlapsTooMuch($0.rect, with: picked) }) {
                _ = protectedRect
                continue
            }
            if !overlapsTooMuch(candidate.rect, with: picked) {
                picked.append(candidate)
            }
        }

        // Fill remaining slots (up to 6, aiming for >= 4) with diverse quiet pockets from BlankMap.
        if picked.count < maxCandidates {
            let stepX = max(map.cell * 4, (bounds.width - size.width) / 4)
            let stepY = max(map.cell * 4, (bounds.height - size.height) / 4)
            var extras: [(score: Double, rect: CGRect)] = []
            var y = bounds.minY
            while y <= bounds.maxY - size.height + 0.5 {
                var x = bounds.minX
                while x <= bounds.maxX - size.width + 0.5 {
                    let rect = clamp(CGRect(origin: CGPoint(x: x, y: y), size: size))
                    var score = map.blankFraction(rect)
                    if let avoidedWindow, rect.intersects(avoidedWindow) {
                        score -= overlapFraction(rect, with: avoidedWindow) * 0.5
                    }
                    if protectedRect != nil {
                        score -= overlapFraction(rect, with: protectedRect) * 2.0
                    }
                    extras.append((score, rect))
                    if stepX <= 0.5 { break }
                    x += stepX
                }
                if stepY <= 0.5 { break }
                y += stepY
            }
            extras.sort { $0.score > $1.score }
            var quietIndex = 1
            for extra in extras {
                guard picked.count < maxCandidates else { break }
                if let protectedRect, overlapFraction(extra.rect, with: protectedRect) > 0.15,
                   picked.count >= minCandidates {
                    _ = protectedRect
                    continue
                }
                if !overlapsTooMuch(extra.rect, with: picked, iouLimit: 0.35, centerDistanceFactor: 0.30) {
                    picked.append(makeCandidate(
                        id: "quiet-\(quietIndex)",
                        rect: extra.rect,
                        kind: .quietAlternate
                    ))
                    quietIndex += 1
                }
            }
        }

        // If display is tight and fewer than 4 strictly distinct spots existed, relax IoU slightly to get up to 4.
        if picked.count < minCandidates {
            for candidate in sortedAnchors {
                guard picked.count < minCandidates else { break }
                if !picked.contains(where: { iou($0.rect, candidate.rect) > 0.75 }) {
                    picked.append(candidate)
                }
            }
        }

        return PlacementCandidateSet(
            original: original,
            region: bounds,
            screenFrame: screenFrame,
            visibleFrame: visibleFrame,
            protectedRect: protectedRect,
            candidates: picked
        )
    }

    /// Rules-only baseline: original BlankSpaceFinder scoring plus a penalty for overlapping a
    /// known focused-editor/caret area.
    static func originalWithFocusedEditorPenalty(
        of size: CGSize,
        in map: BlankMap,
        region: CGRect,
        avoiding window: CGRect?,
        near preferred: CGPoint,
        protectedRect: CGRect?
    ) -> CGRect {
        guard let protectedRect else {
            return BlankSpaceFinder.placement(of: size, in: map, region: region, avoiding: window, near: preferred)
        }
        let area = region.intersection(map.bounds).isNull ? map.bounds : region.intersection(map.bounds)
        let size = CGSize(width: min(size.width, area.width), height: min(size.height, area.height))
        func positions(from start: CGFloat, to end: CGFloat) -> [CGFloat] {
            guard end > start else { return [start] }
            var values = Array(stride(from: start, through: end, by: map.cell))
            if let last = values.last, end - last > 0.5 { values.append(end) }
            return values
        }
        var best: (score: Double, distance: CGFloat, rect: CGRect)?
        for y in positions(from: area.minY, to: area.maxY - size.height) {
            for x in positions(from: area.minX, to: area.maxX - size.width) {
                let rect = CGRect(x: x, y: y, width: size.width, height: size.height)
                let halo = rect.insetBy(dx: -40, dy: -40).intersection(map.bounds)
                let fraction = map.blankFraction(rect)
                var score = fraction * 0.6 + map.blankFraction(halo) * 0.4
                let (c0, c1) = map.columnRange(rect)
                let (r0, r1) = map.rowRange(rect)
                let columns = max(1, c1 - c0)
                func quiet(_ row: Int) -> Bool {
                    Double(map.blankCount(rows: row, row + 1, columns: c0, c1)) / Double(columns) >= BlankSpaceFinder.quietRowFraction
                }
                if fraction >= 0.95 && (r0..<r1).allSatisfy(quiet) {
                    let span = BlankSpaceFinder.expanded(rect, in: map, region: area, minimumHeight: size.height)
                    score = 1 + Double(span.height / area.height) + 0.15 * score
                }
                if let window, rect.intersects(window) {
                    score -= 2 * overlapFraction(rect, with: window)
                }
                if rect.intersects(protectedRect) {
                    // Strong penalty so clear sidebars beat blank active typing areas.
                    score -= 4.0 * overlapFraction(rect, with: protectedRect)
                }
                let distance = hypot(rect.midX - preferred.x, rect.midY - preferred.y)
                if let current = best {
                    if score > current.score + 0.001 || (abs(score - current.score) <= 0.001 && distance < current.distance) {
                        best = (score, distance, rect)
                    }
                } else {
                    best = (score, distance, rect)
                }
            }
        }
        return best?.rect ?? BlankSpaceFinder.placement(of: size, in: map, region: region, avoiding: window, near: preferred)
    }

    /// Converts an AppKit global screen rectangle (bottom-left origin, possibly negative coordinates
    /// on secondary displays) into top-left CGImage pixel coordinates.
    static func appKitToImagePixelRect(_ rect: CGRect, screenFrame: CGRect, imageSize: CGSize) -> CGRect {
        guard screenFrame.width > 0, screenFrame.height > 0 else { return .zero }
        let scaleX = imageSize.width / screenFrame.width
        let scaleY = imageSize.height / screenFrame.height
        let x = (rect.minX - screenFrame.minX) * scaleX
        let y = (screenFrame.maxY - rect.maxY) * scaleY
        let w = rect.width * scaleX
        let h = rect.height * scaleY
        return CGRect(x: x, y: y, width: w, height: h).intersection(CGRect(origin: .zero, size: imageSize))
    }

    static func overlapFraction(_ rect: CGRect, with other: CGRect?) -> Double {
        guard let other, rect.width > 0, rect.height > 0, rect.intersects(other) else { return 0 }
        let intersection = rect.intersection(other)
        guard !intersection.isNull else { return 0 }
        return Double((intersection.width * intersection.height) / (rect.width * rect.height))
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        guard a.intersects(b) else { return 0 }
        let inter = a.intersection(b)
        guard !inter.isNull else { return 0 }
        let interArea = Double(inter.width * inter.height)
        let unionArea = Double(a.width * a.height + b.width * b.height) - interArea
        return unionArea > 0 ? interArea / unionArea : 0
    }

    static func rectsCoincide(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 1.0) -> Bool {
        abs(a.minX - b.minX) <= tolerance &&
        abs(a.minY - b.minY) <= tolerance &&
        abs(a.width - b.width) <= tolerance &&
        abs(a.height - b.height) <= tolerance
    }

    private static func isSidebar(_ kind: PlacementCandidate.Kind) -> Bool {
        switch kind {
        case .leftSidebarTop, .leftSidebarBottom, .rightSidebarTop, .rightSidebarBottom: true
        default: false
        }
    }

    private static func clampedArea(region: CGRect, mapBounds: CGRect, visibleFrame: CGRect) -> CGRect {
        let candidate = region.intersection(mapBounds)
        if !candidate.isNull && candidate.width > 0 && candidate.height > 0 {
            return candidate
        }
        let fallback = visibleFrame.insetBy(dx: 24, dy: 24).intersection(mapBounds)
        return fallback.isNull ? visibleFrame : fallback
    }

    private static func overlapsTooMuch(
        _ rect: CGRect,
        with existing: [PlacementCandidate],
        iouLimit: Double = 0.45,
        centerDistanceFactor: CGFloat = 0.35
    ) -> Bool {
        let minDim = min(rect.width, rect.height)
        for other in existing {
            if iou(rect, other.rect) > iouLimit { return true }
            let dist = hypot(rect.midX - other.rect.midX, rect.midY - other.rect.midY)
            if dist < minDim * centerDistanceFactor { return true }
        }
        return false
    }

    private static func describe(_ rect: CGRect, in frame: CGRect) -> String {
        let relX = frame.width > 0 ? (rect.midX - frame.minX) / frame.width : 0.5
        let relY = frame.height > 0 ? (rect.midY - frame.minY) / frame.height : 0.5
        let horizontal = relX < 0.34 ? "left" : (relX > 0.66 ? "right" : "center")
        let vertical = relY > 0.62 ? "top" : (relY < 0.38 ? "bottom" : "middle")
        if horizontal == "center" && vertical == "middle" { return "center" }
        return "\(vertical)-\(horizontal)"
    }
}
