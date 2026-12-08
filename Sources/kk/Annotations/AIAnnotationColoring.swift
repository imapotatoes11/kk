import AppKit
import CoreGraphics

/// The color the model's marks are drawn in.
enum ScreenMarkColor: String, CaseIterable, Identifiable, Sendable {
    /// Red, unless red would blend into what's behind a mark; then the most distinct accent.
    case dynamic
    case red, orange, yellow, green, blue, purple, white, black

    var id: Self { self }
    var title: String { self == .dynamic ? "Dynamic" : rawValue.capitalized }
    var fixed: AnnotationColor? { AnnotationColor(rawValue: rawValue) }
}

/// How the model's marks look. Kept in Settings → Advanced.
struct ScreenMarkStyle: Equatable, Sendable {
    var color: ScreenMarkColor = .dynamic
    /// Multiplies label and badge text.
    var textScale: CGFloat = 1
    /// Stroke width in points.
    var lineWidth: CGFloat = 3

    static let textScales: ClosedRange<Double> = 0.7...2
    static let lineWidths: ClosedRange<Double> = 1...8
}

/// Picks mark colors that stand out from the screen under each mark.
enum AIAnnotationColoring {
    static let preferred: AnnotationColor = .red
    /// Accent colors dynamic mode chooses from.
    static let candidates: [AnnotationColor] = [.red, .orange, .yellow, .green, .blue, .purple]
    /// Below this distinctness, red is replaced.
    static let threshold = 0.5

    struct RGB: Equatable, Sendable {
        var r: Double, g: Double, b: Double

        init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }
        init(_ color: AnnotationColor) {
            let (r, g, b) = color.components
            self.init(r: Double(r), g: Double(g), b: Double(b))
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
    }

    static func contrast(_ a: RGB, _ b: RGB) -> Double {
        let la = a.luminance, lb = b.luminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// 0–1: how well `color` stands out on `background`, from luminance contrast and, on
    /// colorful backgrounds, hue difference.
    static func distinctness(_ color: AnnotationColor, on background: RGB) -> Double {
        let mark = RGB(color)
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

    static func choose(on background: RGB) -> AnnotationColor {
        if distinctness(preferred, on: background) >= threshold { return preferred }
        return candidates.max { distinctness($0, on: background) < distinctness($1, on: background) } ?? preferred
    }

    /// Applies `mode` to `marks`. Dynamic mode reads the area around each mark in its capture.
    static func apply(_ mode: ScreenMarkColor, to marks: [AIAnnotation], images: [Int: CGImage]) -> [AIAnnotation] {
        if let fixed = mode.fixed { return marks.map { var mark = $0; mark.color = fixed; return mark } }
        var samplers: [Int: Sampler] = [:]
        return marks.map { mark in
            var mark = mark
            mark.color = preferred
            if let image = images[mark.display] {
                let sampler = samplers[mark.display] ?? Sampler(image)
                samplers[mark.display] = sampler
                if let background = sampler?.average(around: mark) { mark.color = choose(on: background) }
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
