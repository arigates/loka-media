import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum MediaError: LocalizedError {
    case cannotRead(String)
    case cannotEncode(String)
    case noVideoTrack
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .cannotRead(let name): return "Could not read \(name)"
        case .cannotEncode(let what): return "Could not encode \(what)"
        case .noVideoTrack: return "The file has no video track"
        case .failed(let message): return message
        }
    }
}

public struct RGBAColor: Equatable, Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double
    public var a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public static let white = RGBAColor(r: 1, g: 1, b: 1)
    public static let black = RGBAColor(r: 0, g: 0, b: 0)
    public static let red = RGBAColor(r: 1, g: 0.23, b: 0.19)

    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }

    /// Black or white, whichever reads better on top of this colour.
    public var contrasting: RGBAColor {
        (0.299 * r + 0.587 * g + 0.114 * b) > 0.6 ? .black : .white
    }
}

public enum ImageFormat: String, CaseIterable, Identifiable, Sendable {
    case original, jpeg, png, heic, webp

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .original: return "Same as Original"
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .webp: return "WebP"
        }
    }

    public var fileExtension: String {
        switch self {
        case .jpeg, .original: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .webp: return "webp"
        }
    }

    public var utType: UTType {
        switch self {
        case .jpeg, .original: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .webp: return .webP
        }
    }
}

public enum ResizeMode: String, CaseIterable, Identifiable, Sendable {
    case none, percent, longEdge, width, height

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .none: return "Don't Resize"
        case .percent: return "Percentage"
        case .longEdge: return "Longest Edge"
        case .width: return "Width"
        case .height: return "Height"
        }
    }
}

public struct ImageSettings: Equatable, Sendable {
    public var format: ImageFormat = .original
    /// JPEG / HEIC quality, 0...1.
    public var quality: Double = 0.75
    /// Reduce PNGs to an optimised colour palette (lossy, much smaller files).
    public var pngLossy = true
    public var pngColors = 256
    public var pngDither = true
    public var keepMetadata = false
    public var resizeMode: ResizeMode = .none
    /// Pixels for edge-based modes.
    public var resizePixels: Double = 1920
    public var resizePercent: Double = 50

    public init() {}
}

public struct ImageOutput {
    public var data: Data
    public var width: Int
    public var height: Int
    public var fileExtension: String
    public var originalBytes: Int
    /// True when the source was already smaller than anything we could produce.
    public var keptOriginal: Bool
}

public enum ImageEngine {
    /// Pixel size with EXIF orientation applied.
    public static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return pixelSize(of: source)
    }

    static func pixelSize(of source: CGImageSource) -> (width: Int, height: Int)? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? (h, w) : (w, h)
    }

    /// Decodes an image upright. When `maxPixel` is smaller than the source the
    /// decoder downsamples while decoding, which is much faster than decode-then-scale.
    public static func loadImage(url: URL, maxPixel: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return loadImage(source: source, maxPixel: maxPixel)
    }

    static func loadImage(source: CGImageSource, maxPixel: Int?) -> CGImage? {
        guard let size = pixelSize(of: source) else { return nil }
        let longEdge = max(size.width, size.height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(maxPixel ?? longEdge, longEdge),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func scale(width: Int, height: Int, settings: ImageSettings) -> Double {
        let w = Double(width), h = Double(height)
        let s: Double
        switch settings.resizeMode {
        case .none: s = 1
        case .percent: s = settings.resizePercent / 100
        case .longEdge: s = settings.resizePixels / max(w, h)
        case .width: s = settings.resizePixels / w
        case .height: s = settings.resizePixels / h
        }
        // Never upscale: it only adds bytes.
        return min(1, max(s, 1 / max(w, h)))
    }

    static func hasAlpha(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: return true
        }
    }

    static func sourceFormat(_ source: CGImageSource) -> ImageFormat? {
        guard let id = CGImageSourceGetType(source) as String?, let type = UTType(id) else { return nil }
        if type.conforms(to: .jpeg) { return .jpeg }
        if type.conforms(to: .png) { return .png }
        if type.conforms(to: .heic) || type.conforms(to: .heif) { return .heic }
        if type.conforms(to: .webP) { return .webp }
        return nil
    }

    /// Full pipeline: decode (+resize) → optional watermark → encode.
    public static func process(url: URL, settings: ImageSettings, watermark: WatermarkSettings? = nil,
                               background: BackgroundRemovalSettings? = nil) throws -> ImageOutput {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let size = pixelSize(of: source)
        else { throw MediaError.cannotRead(url.lastPathComponent) }

        let originalBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let s = scale(width: size.width, height: size.height, settings: settings)
        let maxPixel = max(1, Int((Double(max(size.width, size.height)) * s).rounded()))
        guard var image = loadImage(source: source, maxPixel: maxPixel) else {
            throw MediaError.cannotRead(url.lastPathComponent)
        }
        if let background { image = try BackgroundRemover.apply(to: image, settings: background) }
        if let watermark { image = Watermarker.apply(to: image, settings: watermark) }

        let srcFormat = sourceFormat(source)
        var format = settings.format
        if format == .original {
            format = srcFormat ?? (hasAlpha(image) ? .png : .jpeg)
        }

        var metadata: [CFString: Any] = [:]
        if settings.keepMetadata, let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
                if let value = props[key] { metadata[key] = value }
            }
            if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = nil // pixels are already upright
                metadata[kCGImagePropertyTIFFDictionary] = tiff
            }
        }

        let data = try encode(image, format: format, settings: settings, metadata: metadata)

        // If we changed nothing visible and still came out bigger, the source wins.
        if s >= 1, watermark == nil, background == nil, format == srcFormat, originalBytes > 0, data.count >= originalBytes,
           let original = try? Data(contentsOf: url) {
            return ImageOutput(data: original, width: image.width, height: image.height,
                               fileExtension: url.pathExtension.isEmpty ? format.fileExtension : url.pathExtension,
                               originalBytes: originalBytes, keptOriginal: true)
        }
        return ImageOutput(data: data, width: image.width, height: image.height,
                           fileExtension: format.fileExtension, originalBytes: originalBytes, keptOriginal: false)
    }

    public static func encode(_ image: CGImage, format: ImageFormat, settings: ImageSettings,
                              metadata: [CFString: Any] = [:]) throws -> Data {
        var format = format
        if format == .original { format = hasAlpha(image) ? .png : .jpeg }

        if format == .png, settings.pngLossy,
           let data = PNGQuantizer.encode(image, maxColors: settings.pngColors, dither: settings.pngDither) {
            return data
        }

        if format == .webp {
            guard let data = WebPEncoder.encode(image, quality: settings.quality) else {
                let tooLarge = max(image.width, image.height) > WebPEncoder.maxDimension
                throw MediaError.cannotEncode(tooLarge ? "WebP: images over \(WebPEncoder.maxDimension) px per side are not supported" : "WebP")
            }
            return data
        }

        var image = image
        var props = metadata
        if format == .jpeg {
            if hasAlpha(image) { image = flatten(image) }
            props[kCGImagePropertyJFIFDictionary] = [kCGImagePropertyJFIFIsProgressive: true]
        }
        if format != .png {
            props[kCGImageDestinationLossyCompressionQuality] = min(1, max(0.01, settings.quality))
            props[kCGImageDestinationOptimizeColorForSharing] = true
        }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, format.utType.identifier as CFString, 1, nil) else {
            throw MediaError.cannotEncode(format.title)
        }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw MediaError.cannotEncode(format.title) }
        return data as Data
    }

    /// Rotates by a quarter turn.
    public static func rotated(_ image: CGImage, clockwise: Bool) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let ctx = makeContext(width: image.height, height: image.width, opaque: !hasAlpha(image)) else { return nil }
        if clockwise {
            ctx.translateBy(x: 0, y: w)
            ctx.rotate(by: -.pi / 2)
        } else {
            ctx.translateBy(x: h, y: 0)
            ctx.rotate(by: .pi / 2)
        }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    /// Crops to a rectangle given in pixels with a top-left origin.
    public static func cropped(_ image: CGImage, to rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let area = rect.integral.intersection(bounds)
        guard area.width >= 1, area.height >= 1 else { return nil }
        return image.cropping(to: area)
    }

    static func makeContext(width: Int, height: Int, opaque: Bool = false) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: space, bitmapInfo: alpha.rawValue)
    }

    /// JPEG has no alpha channel: composite over white.
    static func flatten(_ image: CGImage) -> CGImage {
        guard let ctx = makeContext(width: image.width, height: image.height, opaque: true) else { return image }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.draw(image, in: rect)
        return ctx.makeImage() ?? image
    }
}
