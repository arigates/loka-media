import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum PDFPageSize: String, CaseIterable, Identifiable, Sendable {
    /// The page is exactly as large as the picture (plus margins).
    case fit, a4, letter

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .fit: return "Same as Image"
        case .a4: return "A4"
        case .letter: return "US Letter"
        }
    }

    /// Portrait size in points. Nil when the page follows the picture.
    var points: CGSize? {
        switch self {
        case .fit: return nil
        case .a4: return CGSize(width: 595, height: 842)
        case .letter: return CGSize(width: 612, height: 792)
        }
    }
}

public enum PDFPageOrientation: String, CaseIterable, Identifiable, Sendable {
    /// Portrait for tall pictures, landscape for wide ones.
    case automatic, portrait, landscape

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .portrait: return "Portrait"
        case .landscape: return "Landscape"
        }
    }
}

public struct ImagePDFSettings: Equatable, Sendable {
    public var pageSize = PDFPageSize.fit
    /// Only used with a fixed page size.
    public var orientation = PDFPageOrientation.automatic
    /// White space around the picture, in points (72 per inch).
    public var margin: Double = 0
    /// Keeps every pixel: JPEGs are embedded untouched, everything else is stored without loss.
    /// When false, pictures are stored as JPEG at `quality`, which makes much smaller files.
    public var lossless = false
    public var quality: Double = 0.85

    public init() {}
}

/// Builds a PDF with one picture per page.
public enum ImagesToPDF {
    /// PDF pages cannot be larger than this, in points.
    static let maxPage: CGFloat = 14400

    /// Where a picture goes: the page size and the picture's rectangle on it, in points.
    /// `dpi` is the picture's own resolution; 72 means one pixel per point.
    public static func layout(pixelWidth: Int, pixelHeight: Int, dpi: Double = 72,
                              settings: ImagePDFSettings) -> (page: CGSize, image: CGRect) {
        let resolution = dpi.isFinite && dpi >= 1 ? dpi : 72
        var width = max(1, CGFloat(pixelWidth)) * 72 / CGFloat(resolution)
        var height = max(1, CGFloat(pixelHeight)) * 72 / CGFloat(resolution)

        guard let fixed = settings.pageSize.points else {
            let margin = CGFloat(max(0, settings.margin))
            let shrink = min(1, (maxPage - 2 * margin) / max(width, height))
            width *= shrink
            height *= shrink
            return (CGSize(width: width + 2 * margin, height: height + 2 * margin),
                    CGRect(x: margin, y: margin, width: width, height: height))
        }

        let landscape: Bool
        switch settings.orientation {
        case .automatic: landscape = width > height
        case .portrait: landscape = false
        case .landscape: landscape = true
        }
        let page = landscape ? CGSize(width: fixed.height, height: fixed.width) : fixed
        // A margin can never swallow the whole page.
        let margin = CGFloat(min(max(0, settings.margin), Double(min(page.width, page.height)) / 2 - 18))
        let room = CGSize(width: page.width - 2 * margin, height: page.height - 2 * margin)
        let scale = min(room.width / width, room.height / height)
        let size = CGSize(width: width * scale, height: height * scale)
        return (page, CGRect(x: (page.width - size.width) / 2, y: (page.height - size.height) / 2,
                             width: size.width, height: size.height))
    }

    /// Writes `images`, in order, as the pages of one PDF at `output`, replacing a file already there.
    /// Returns the number of pages. Nothing is left behind when it throws or is cancelled.
    @discardableResult
    public static func write(images: [URL], to output: URL, settings: ImagePDFSettings,
                             progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws -> Int {
        guard !images.isEmpty else { throw MediaError.failed("Add at least one image") }
        // Build in a temporary file so a failure never leaves half a PDF where the result should be.
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("loka-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temp) }
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(temp as CFURL, mediaBox: &box, [kCGPDFContextCreator: "Loka Media"] as CFDictionary) else {
            throw MediaError.cannotEncode("PDF")
        }
        do {
            for (step, url) in images.enumerated() {
                if isCancelled() { throw CancellationError() }
                try autoreleasepool { try addPage(url, to: context, settings: settings) }
                progress(Double(step + 1) / Double(images.count))
            }
        } catch {
            context.closePDF()
            throw error
        }
        context.closePDF()

        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
        try FileManager.default.moveItem(at: temp, to: output)
        return images.count
    }

    private static func addPage(_ url: URL, to context: CGContext, settings: ImagePDFSettings) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let size = ImageEngine.pixelSize(of: source) else {
            throw MediaError.cannotRead(url.lastPathComponent)
        }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 72
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        // An upright JPEG can go into the PDF byte for byte, with no second round of compression.
        let isUprightJPEG = (CGImageSourceGetType(source) as String?) == UTType.jpeg.identifier && orientation == 1
        let original = isUprightJPEG ? try? Data(contentsOf: url) : nil

        var picture: CGImage?
        if settings.lossless {
            picture = original.flatMap(jpegImage) ?? ImageEngine.loadImage(source: source, maxPixel: nil)
        } else if let decoded = ImageEngine.loadImage(source: source, maxPixel: nil) {
            var data = try baselineJPEG(decoded, quality: settings.quality)
            // Compressing a JPEG again must never make it bigger than it was.
            if let original, original.count <= data.count { data = original }
            picture = jpegImage(data) ?? decoded
        }
        guard let picture else { throw MediaError.cannotRead(url.lastPathComponent) }

        let place = layout(pixelWidth: size.width, pixelHeight: size.height, dpi: dpi, settings: settings)
        var mediaBox = CGRect(origin: .zero, size: place.page)
        let info = [kCGPDFContextMediaBox: Data(bytes: &mediaBox, count: MemoryLayout<CGRect>.size)] as CFDictionary
        context.beginPDFPage(info)
        context.interpolationQuality = .high
        context.draw(picture, in: place.image)
        context.endPDFPage()
    }

    /// An image that still carries its JPEG bytes, which the PDF writer stores as they are.
    private static func jpegImage(_ data: Data) -> CGImage? {
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func baselineJPEG(_ image: CGImage, quality: Double) throws -> Data {
        let opaque = ImageEngine.hasAlpha(image) ? ImageEngine.flatten(image) : image
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MediaError.cannotEncode("JPEG")
        }
        CGImageDestinationAddImage(destination, opaque, [kCGImageDestinationLossyCompressionQuality: min(1, max(0.05, quality))] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw MediaError.cannotEncode("JPEG") }
        return data as Data
    }
}
