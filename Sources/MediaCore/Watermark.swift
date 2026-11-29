import CoreGraphics
import CoreText
import Foundation

public struct WatermarkSettings: Equatable, Hashable, Sendable {
    public enum Kind: String, CaseIterable, Identifiable, Sendable {
        case text, image
        public var id: String { rawValue }
    }

    /// Row-major 3×3 grid, top-left first.
    public enum Position: Int, CaseIterable, Sendable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
    }

    public var kind: Kind = .text
    public var text = "© Your Name"
    public var bold = true
    public var color = RGBAColor.white
    public var shadow = true
    public var imageURL: URL?
    /// Watermark width as a fraction of the image width.
    public var size: Double = 0.3
    public var opacity: Double = 0.75
    public var position: Position = .bottomRight
    /// Fraction of the image's shorter edge.
    public var margin: Double = 0.03
    /// Degrees, clockwise.
    public var rotation: Double = 0
    public var tiled = false

    public init() {}
}

public enum Watermarker {
    public static func apply(to image: CGImage, settings s: WatermarkSettings) -> CGImage {
        let W = CGFloat(image.width), H = CGFloat(image.height)
        guard let stamp = makeStamp(s, targetWidth: max(8, W * s.size)),
              let ctx = ImageEngine.makeContext(width: image.width, height: image.height,
                                                opaque: !ImageEngine.hasAlpha(image))
        else { return image }

        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: W, height: H))
        ctx.setAlpha(min(1, max(0, s.opacity)))

        let sw = stamp.size.width, sh = stamp.size.height
        let angle = -s.rotation * .pi / 180 // context is y-up

        if s.tiled {
            // Rotate the whole grid around the image centre and cover the diagonal.
            let diagonal = hypot(W, H)
            let stepX = sw * 1.5, stepY = max(sh * 2.6, sw * 0.5)
            ctx.translateBy(x: W / 2, y: H / 2)
            ctx.rotate(by: angle)
            var row = 0
            var y = -diagonal / 2
            while y < diagonal / 2 + sh {
                var x = -diagonal / 2 - (row % 2 == 0 ? 0 : stepX / 2)
                while x < diagonal / 2 + sw {
                    ctx.draw(stamp.image, in: CGRect(x: x, y: y, width: sw, height: sh))
                    x += stepX
                }
                y += stepY
                row += 1
            }
        } else {
            let m = s.margin * min(W, H)
            let col = s.position.rawValue % 3, r = s.position.rawValue / 3
            let cx = col == 0 ? m + sw / 2 : col == 1 ? W / 2 : W - m - sw / 2
            let cy = r == 0 ? H - m - sh / 2 : r == 1 ? H / 2 : m + sh / 2
            ctx.translateBy(x: cx, y: cy)
            ctx.rotate(by: angle)
            ctx.draw(stamp.image, in: CGRect(x: -sw / 2, y: -sh / 2, width: sw, height: sh))
        }
        return ctx.makeImage() ?? image
    }

    private static func makeStamp(_ s: WatermarkSettings, targetWidth: CGFloat) -> (image: CGImage, size: CGSize)? {
        switch s.kind {
        case .image:
            guard let url = s.imageURL, let logo = ImageEngine.loadImage(url: url), logo.width > 0 else { return nil }
            let height = targetWidth * CGFloat(logo.height) / CGFloat(logo.width)
            return (logo, CGSize(width: targetWidth, height: height))

        case .text:
            let text = s.text.isEmpty ? " " : s.text
            func line(_ fontSize: CGFloat) -> CTLine {
                let font = CTFontCreateUIFontForLanguage(s.bold ? .emphasizedSystem : .system, fontSize, nil)
                    ?? CTFontCreateWithName("Helvetica" as CFString, fontSize, nil)
                let attrs: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): s.color.cgColor,
                ]
                return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            }
            // Measure at a reference size, then pick the size that hits the target width.
            let reference = CTLineGetTypographicBounds(line(100), nil, nil, nil)
            guard reference > 0 else { return nil }
            let fontSize = max(4, 100 * targetWidth / CGFloat(reference))
            let final = line(fontSize)
            var ascent: CGFloat = 0, descent: CGFloat = 0
            let width = CGFloat(CTLineGetTypographicBounds(final, &ascent, &descent, nil))
            let pad = s.shadow ? fontSize * 0.25 : 2
            let size = CGSize(width: ceil(width + pad * 2), height: ceil(ascent + descent + pad * 2))
            guard let ctx = ImageEngine.makeContext(width: Int(size.width), height: Int(size.height)) else { return nil }
            if s.shadow {
                ctx.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.03), blur: fontSize * 0.1,
                              color: CGColor(gray: 0, alpha: 0.55))
            }
            ctx.textPosition = CGPoint(x: pad, y: pad + descent)
            CTLineDraw(final, ctx)
            guard let image = ctx.makeImage() else { return nil }
            return (image, size)
        }
    }
}
