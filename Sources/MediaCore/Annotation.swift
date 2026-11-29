import CoreGraphics
import CoreText
import Foundation

/// A drawable mark on an image. All geometry is in image pixels, origin top-left.
public struct Annotation: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable {
        case arrow, line, rectangle, ellipse, text, pen, badge
    }

    public var id = UUID()
    public var kind: Kind
    public var start: CGPoint
    public var end: CGPoint
    public var points: [CGPoint] = []
    public var text = ""
    public var color = RGBAColor.red
    public var lineWidth: CGFloat = 6
    public var fontSize: CGFloat = 48
    public var textBackground = false

    public init(kind: Kind, start: CGPoint, end: CGPoint? = nil) {
        self.kind = kind
        self.start = start
        self.end = end ?? start
        if kind == .pen { points = [start] }
    }

    /// Shapes defined by two draggable points.
    public var isTwoPoint: Bool {
        switch kind {
        case .arrow, .line, .rectangle, .ellipse: return true
        default: return false
        }
    }

    public var hasText: Bool { kind == .text || kind == .badge }

    public mutating func translate(dx: CGFloat, dy: CGFloat) {
        start.x += dx; start.y += dy
        end.x += dx; end.y += dy
        for i in points.indices {
            points[i].x += dx
            points[i].y += dy
        }
    }
}

public enum AnnotationRenderer {
    /// Burns the annotations into a copy of the image at full resolution.
    public static func render(image: CGImage, annotations: [Annotation]) -> CGImage? {
        let w = image.width, h = image.height
        guard let ctx = ImageEngine.makeContext(width: w, height: h, opaque: !ImageEngine.hasAlpha(image)) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Flip to the top-left origin the annotations use.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        for annotation in annotations { draw(annotation, in: ctx) }
        return ctx.makeImage()
    }

    /// Draws into a context whose origin is top-left with y pointing down.
    /// Used both for the on-screen canvas and for export, so they always match.
    public static func draw(_ a: Annotation, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(a.color.cgColor)
        ctx.setFillColor(a.color.cgColor)
        ctx.setLineWidth(a.lineWidth)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        switch a.kind {
        case .line:
            ctx.move(to: a.start)
            ctx.addLine(to: a.end)
            ctx.strokePath()

        case .arrow:
            let dx = a.end.x - a.start.x, dy = a.end.y - a.start.y
            let length = hypot(dx, dy)
            guard length > 0.5 else { return }
            let ux = dx / length, uy = dy / length
            let head = min(max(a.lineWidth * 4.5, 14), length * 0.7)
            let half = head * 0.5
            let base = CGPoint(x: a.end.x - ux * head, y: a.end.y - uy * head)
            ctx.move(to: a.start)
            ctx.addLine(to: base)
            ctx.strokePath()
            ctx.move(to: a.end)
            ctx.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
            ctx.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
            ctx.closePath()
            ctx.fillPath()

        case .rectangle:
            let rect = CGRect(a.start, a.end)
            let radius = min(a.lineWidth, rect.width / 2, rect.height / 2)
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.strokePath()

        case .ellipse:
            ctx.strokeEllipse(in: CGRect(a.start, a.end))

        case .pen:
            guard let first = a.points.first else { return }
            if a.points.count == 1 {
                ctx.fillEllipse(in: CGRect(x: first.x - a.lineWidth / 2, y: first.y - a.lineWidth / 2,
                                           width: a.lineWidth, height: a.lineWidth))
            } else {
                ctx.addLines(between: a.points)
                ctx.strokePath()
            }

        case .text:
            let layout = textLayout(a)
            let pad = textPadding(a)
            var textColor = a.color
            if a.textBackground {
                let box = CGRect(origin: a.start, size: layout.size)
                let radius = min(a.fontSize * 0.3, box.height / 2)
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: radius, cornerHeight: radius, transform: nil))
                ctx.fillPath()
                textColor = a.color.contrasting
            }
            let lines = makeLines(a, color: textColor)
            for (i, line) in lines.enumerated() {
                drawLine(line, at: CGPoint(x: a.start.x + pad,
                                           y: a.start.y + pad + layout.ascent + CGFloat(i) * layout.lineHeight), in: ctx)
            }

        case .badge:
            let radius = badgeRadius(a)
            let circle = CGRect(x: a.start.x - radius, y: a.start.y - radius, width: radius * 2, height: radius * 2)
            ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(a.color.contrasting.cgColor)
            ctx.setLineWidth(radius * 0.12)
            ctx.strokeEllipse(in: circle.insetBy(dx: radius * 0.06, dy: radius * 0.06))
            guard let line = makeLines(a, color: a.color.contrasting).first else { return }
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil))
            let capHeight = CTFontGetCapHeight(font(a.fontSize))
            drawLine(line, at: CGPoint(x: a.start.x - width / 2, y: a.start.y + capHeight / 2), in: ctx)
        }
    }

    // MARK: Geometry

    /// Where an annotation ends up after the image is rotated a quarter turn.
    /// `imageSize` is the size before rotating. Text stays upright and keeps its centre.
    public static func rotated(_ a: Annotation, clockwise: Bool, imageSize: CGSize) -> Annotation {
        func map(_ p: CGPoint) -> CGPoint {
            clockwise ? CGPoint(x: imageSize.height - p.y, y: p.x) : CGPoint(x: p.y, y: imageSize.width - p.x)
        }
        var result = a
        if a.kind == .text {
            let box = bounds(of: a)
            let centre = map(CGPoint(x: box.midX, y: box.midY))
            result.start = CGPoint(x: centre.x - box.width / 2, y: centre.y - box.height / 2)
            result.end = result.start
        } else {
            result.start = map(a.start)
            result.end = map(a.end)
            result.points = a.points.map(map)
        }
        return result
    }

    public static func bounds(of a: Annotation) -> CGRect {
        switch a.kind {
        case .arrow, .line, .rectangle, .ellipse:
            return CGRect(a.start, a.end).insetBy(dx: -a.lineWidth / 2, dy: -a.lineWidth / 2)
        case .pen:
            guard let first = a.points.first else { return .zero }
            var rect = CGRect(origin: first, size: .zero)
            for p in a.points { rect = rect.union(CGRect(origin: p, size: .zero)) }
            return rect.insetBy(dx: -a.lineWidth / 2, dy: -a.lineWidth / 2)
        case .text:
            return CGRect(origin: a.start, size: textLayout(a).size)
        case .badge:
            let r = badgeRadius(a)
            return CGRect(x: a.start.x - r, y: a.start.y - r, width: r * 2, height: r * 2)
        }
    }

    public static func hitTest(_ a: Annotation, at p: CGPoint, tolerance: CGFloat) -> Bool {
        switch a.kind {
        case .arrow, .line:
            return distance(p, toSegment: a.start, a.end) <= max(a.lineWidth / 2, tolerance)
        case .pen:
            let reach = max(a.lineWidth / 2, tolerance)
            if a.points.count == 1 { return hypot(p.x - a.points[0].x, p.y - a.points[0].y) <= reach }
            for i in 1..<max(1, a.points.count) where distance(p, toSegment: a.points[i - 1], a.points[i]) <= reach {
                return true
            }
            return false
        default:
            return bounds(of: a).insetBy(dx: -tolerance / 2, dy: -tolerance / 2).contains(p)
        }
    }

    static func distance(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    // MARK: Text

    private static func font(_ size: CGFloat) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, max(1, size), nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, max(1, size), nil)
    }

    private static func badgeRadius(_ a: Annotation) -> CGFloat { a.fontSize * 0.85 }

    private static func textPadding(_ a: Annotation) -> CGFloat { a.textBackground ? a.fontSize * 0.35 : 0 }

    private static func makeLines(_ a: Annotation, color: RGBAColor) -> [CTLine] {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font(a.fontSize),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
        ]
        let text = a.text.isEmpty ? " " : a.text
        return text.components(separatedBy: "\n").map {
            CTLineCreateWithAttributedString(NSAttributedString(string: $0.isEmpty ? " " : $0, attributes: attrs))
        }
    }

    private static func textLayout(_ a: Annotation) -> (size: CGSize, ascent: CGFloat, lineHeight: CGFloat) {
        let f = font(a.fontSize)
        let ascent = CTFontGetAscent(f)
        let lineHeight = ascent + CTFontGetDescent(f) + CTFontGetLeading(f)
        let lines = makeLines(a, color: a.color)
        let width = lines.map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) }.max() ?? 0
        let pad = textPadding(a)
        return (CGSize(width: width + pad * 2, height: lineHeight * CGFloat(lines.count) + pad * 2), ascent, lineHeight)
    }

    private static func drawLine(_ line: CTLine, at baseline: CGPoint, in ctx: CGContext) {
        ctx.saveGState()
        // The context is flipped (y-down), so flip glyphs back upright.
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = baseline
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

extension CGRect {
    init(_ a: CGPoint, _ b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
