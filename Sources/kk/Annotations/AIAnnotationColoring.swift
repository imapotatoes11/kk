import AppKit
import CoreGraphics
import SwiftUI

/// The preferred default color for model marks that don't carry a semantic color.
enum ScreenMarkColor: String, CaseIterable, Identifiable, Sendable {
    case red, orange, yellow, green, blue, purple, white, black

    var id: Self { self }
    var title: String { rawValue.capitalized }
    var annotationColor: AnnotationColor { AnnotationColor(rawValue: rawValue) ?? .red }
}

/// How the model's marks look. Kept in Settings → Advanced.
struct ScreenMarkStyle: Equatable, Sendable {
    var color: ScreenMarkColor = .red
    /// Multiplies label and badge text.
    var textScale: CGFloat = 1
    /// Stroke width in points.
    var lineWidth: CGFloat = 3

    static let textScales: ClosedRange<Double> = 0.7...2
    static let lineWidths: ClosedRange<Double> = 1...8
}

/// Keeps the model's mark colors legible over the screen under each mark. A color the model
/// picked keeps its identity: only its hue, saturation, and brightness shift, within limits.
enum AIAnnotationColoring {
    static let preferred: AnnotationColor = .red
    /// Used for marks the model left uncolored when no shade of red stands out. Blue, not
    /// green, so a red/green pair never reads as wrong/right by accident.
    static let alternate: AnnotationColor = .blue
    /// Colors the model can ask for.
    static let palette: [AnnotationColor] = [.red, .orange, .yellow, .green, .blue, .purple]
    /// Below this distinctness, a color's shade is adjusted.
    static let threshold = 0.5
    /// How far dynamic mode may move a color: hue in degrees, saturation and brightness in 0–1.
    static let maxHueShift = 15.0
    static let maxSaturationShift = 0.35
    static let maxBrightnessShift = 0.4

    struct RGB: Hashable, Sendable {
        var r: Double, g: Double, b: Double

        init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
        init(_ color: AnnotationColor) {
            let (r, g, b) = color.components
            self.init(r: Double(r), g: Double(g), b: Double(b))
        }

        init(hue: Double, saturation: Double, brightness: Double) {
            let h = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 60
            let s = min(max(saturation, 0), 1), v = min(max(brightness, 0), 1)
            let c = v * s, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = v - c
            let (r, g, b): (Double, Double, Double) = switch Int(h) {
            case 0: (c, x, 0)
            case 1: (x, c, 0)
            case 2: (0, c, x)
            case 3: (0, x, c)
            case 4: (x, 0, c)
            default: (c, 0, x)
            }
            self.init(r: r + m, g: g + m, b: b + m)
        }

        var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        var hueSaturation: (hue: Double, saturation: Double) {
            let maxValue = max(r, g, b), minValue = min(r, g, b), delta = maxValue - minValue
            guard delta > 0.0001 else { return (0, 0) }
            var hue: Double
            if maxValue == r { hue = (g - b) / delta }
            else if maxValue == g { hue = (b - r) / delta + 2 }
            else { hue = (r - g) / delta + 4 }
            hue = (hue * 60).truncatingRemainder(dividingBy: 360)
            if hue < 0 { hue += 360 }
            return (hue, maxValue == 0 ? 0 : delta / maxValue)
        }

        var brightness: Double { max(r, g, b) }

        var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
        var color: Color { Color(cgColor: cgColor) }
        /// Whether text on this color reads better in black than white.
        var prefersDarkText: Bool { luminance > 0.33 }
    }

    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let la = a.luminance, lb = b.luminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// 0–1: how well `mark` stands out on `background`, from luminance contrast and, on
    /// colorful backgrounds, hue difference.
    static func distinctness(_ mark: RGB, on background: RGB) -> Double {
        let contrastScore = min(contrast(mark, background), 4.5) / 4.5
        let (backgroundHue, backgroundSaturation) = background.hueSaturation
        let hueScore: Double
        if backgroundSaturation < 0.18 {
            hueScore = 0.5 // A neutral background doesn't clash with any hue.
        } else {
            let difference = abs(mark.hueSaturation.hue - backgroundHue)
            hueScore = min(difference, 360 - difference) / 180
        }
        return 0.55 * contrastScore + 0.45 * hueScore
    }

    static func distinctness(_ color: AnnotationColor, on background: RGB) -> Double {
        distinctness(RGB(color), on: background)
    }

    /// The shade of `color` closest to it that stands out on `background`, or the most distinct
    /// shade within the shift limits when none does.
    static func adjusted(_ color: AnnotationColor, on background: RGB) -> (shade: RGB, distinctness: Double) {
        let base = RGB(color)
        let baseScore = distinctness(base, on: background)
        if baseScore >= threshold { return (base, baseScore) }
        let (hue, saturation) = base.hueSaturation
        let brightness = base.brightness
        let steps = [0.0, -0.5, 0.5, -1, 1]
        var passing: (shade: RGB, score: Double, cost: Double)?
        var best = (shade: base, score: baseScore)
        for dh in steps {
            for ds in steps {
                for dv in steps {
                    // Neutral colors have no hue or saturation to move.
                    if saturation < 0.05 && (dh != 0 || ds != 0) { continue }
                    let shade = RGB(hue: hue + dh * maxHueShift,
                                    saturation: saturation + ds * maxSaturationShift,
                                    brightness: brightness + dv * maxBrightnessShift)
                    let score = distinctness(shade, on: background)
                    if score > best.score { best = (shade, score) }
                    guard score >= threshold else { continue }
                    let cost = abs(dh) + abs(ds) + abs(dv)
                    if passing == nil || cost < passing!.cost || (cost == passing!.cost && score > passing!.score) {
                        passing = (shade, score, cost)
                    }
                }
            }
        }
        if let passing { return (passing.shade, passing.score) }
        return (best.shade, best.score)
    }

    /// The shade a mark is drawn in on `background`. Semantic/model-colored marks keep their
    /// color family; uncolored marks fall back to an alternate color when no shade stands out.
    static func shade(for color: AnnotationColor, chosen: Bool, on background: RGB, preferred: AnnotationColor = Self.preferred) -> (color: AnnotationColor, shade: RGB) {
        let first = adjusted(color, on: background)
        if chosen || color != preferred || first.distinctness >= threshold { return (color, first.shade) }
        let fallbackColor: AnnotationColor = color == alternate ? Self.preferred : alternate
        let fallback = adjusted(fallbackColor, on: background)
        return fallback.distinctness > first.distinctness ? (fallbackColor, fallback.shade) : (color, first.shade)
    }

    /// Applies `preferredColor` as the default for marks without a semantic color, then reads the
    /// area around each mark in its capture to shift hue, saturation, or brightness for contrast.
    static func apply(_ preferredColor: ScreenMarkColor, to marks: [AIAnnotation], images: [Int: CGImage]) -> [AIAnnotation] {
        let fallback = preferredColor.annotationColor
        var samplers: [Int: Sampler] = [:]
        return marks.map { mark in
            var mark = mark
            let semantic = mark.hasSemanticColor
            let baseColor = semantic ? mark.color : fallback
            mark.color = baseColor
            mark.shade = nil
            if let image = images[mark.display] {
                let sampler = samplers[mark.display] ?? Sampler(image)
                samplers[mark.display] = sampler
                if let background = sampler?.average(around: mark) {
                    let result = shade(for: baseColor, chosen: semantic, on: background, preferred: fallback)
                    mark.color = result.color
                    if result.shade != RGB(result.color) { mark.shade = result.shade }
                }
            }
            return mark
        }
    }

    /// A small copy of a capture for reading average colors.
    struct Sampler {
        let width: Int, height: Int
        let pixels: [UInt8]

        init?(_ image: CGImage, width: Int = 320) {
            let height = max(1, Int((CGFloat(width) * CGFloat(image.height) / CGFloat(max(1, image.width))).rounded()))
            self.width = width
            self.height = height
            var buffer = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
                guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            pixels = buffer
        }

        /// The average color where the mark's strokes and label are drawn: a band around a box
        /// or ellipse, the area around an arrow or point.
        func average(around mark: AIAnnotation) -> RGB? {
            let outer = mark.bounds.insetBy(dx: -14, dy: -14)
            var inner: CGRect?
            switch mark.shape {
            case .box(let rect), .ellipse(let rect):
                if rect.width > 40 && rect.height > 40 { inner = rect.insetBy(dx: 10, dy: 10) }
            default: break
            }
            let x0 = max(0, Int(outer.minX / 1000 * CGFloat(width))), x1 = min(width, Int(ceil(outer.maxX / 1000 * CGFloat(width))))
            let y0 = max(0, Int(outer.minY / 1000 * CGFloat(height))), y1 = min(height, Int(ceil(outer.maxY / 1000 * CGFloat(height))))
            guard x1 > x0, y1 > y0 else { return nil }
            var total = (0.0, 0.0, 0.0), count = 0.0
            for y in y0..<y1 {
                for x in x0..<x1 {
                    if let inner {
                        let point = CGPoint(x: (CGFloat(x) + 0.5) / CGFloat(width) * 1000, y: (CGFloat(y) + 0.5) / CGFloat(height) * 1000)
                        if inner.contains(point) { continue }
                    }
                    let index = (y * width + x) * 4
                    total.0 += Double(pixels[index]); total.1 += Double(pixels[index + 1]); total.2 += Double(pixels[index + 2])
                    count += 1
                }
            }
            guard count > 0 else { return nil }
            return RGB(r: total.0 / count / 255, g: total.1 / count / 255, b: total.2 / count / 255)
        }
    }
}
