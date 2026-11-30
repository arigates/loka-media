import CoreGraphics
import Foundation
import Quartz

public enum PDFPreset: String, CaseIterable, Identifiable, Sendable {
    case high, balanced, small, custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .high: return "High Quality"
        case .balanced: return "Balanced"
        case .small: return "Smallest File"
        case .custom: return "Custom"
        }
    }
}

public struct PDFSettings: Equatable, Sendable {
    public var preset: PDFPreset = .balanced
    /// JPEG quality for the images inside the PDF, 0...1. Used by the custom preset.
    public var customQuality: Double = 0.5
    /// Longest side an embedded image may keep, in pixels. Used by the custom preset.
    public var customMaxPixels: Double = 1600

    public init() {}

    public var imageQuality: Double {
        switch preset {
        case .high: return 0.75
        case .balanced: return 0.5
        case .small: return 0.3
        case .custom: return min(1, max(0.05, customQuality))
        }
    }

    public var maxImagePixels: Int {
        switch preset {
        case .high: return 2400
        case .balanced: return 1600
        case .small: return 1000
        case .custom: return Int(min(10000, max(200, customMaxPixels)))
        }
    }
}

public struct PDFOutput: Sendable {
    public var originalBytes: Int
    public var bytes: Int
    public var pageCount: Int
    /// True when the result would not have been smaller, so nothing was written.
    public var alreadyOptimised: Bool
}

/// Shrinks PDFs by recompressing and downsampling the images inside them with a
/// Quartz filter (the mechanism behind Preview's "Reduce File Size"). Text and
/// vector graphics are not rasterised, so they stay sharp and selectable.
public enum PDFCompressor {
    public static func pageCount(of url: URL) -> Int? {
        PDFDocument(url: url)?.pageCount
    }

    /// First page, for list thumbnails.
    public static func thumbnail(of url: URL, maxPixel: CGFloat) -> CGImage? {
        guard let page = PDFDocument(url: url)?.page(at: 0) else { return nil }
        let image = page.thumbnail(of: CGSize(width: maxPixel, height: maxPixel), for: .cropBox)
        return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    public static func compress(input: URL, output: URL, settings: PDFSettings) throws -> PDFOutput {
        guard let document = PDFDocument(url: input) else { throw MediaError.cannotRead(input.lastPathComponent) }
        // Rewriting a protected PDF would silently strip its protection, so those are refused.
        guard !document.isLocked, !document.isEncrypted else {
            throw MediaError.failed("This PDF is password-protected")
        }
        let originalBytes = (try? input.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0

        // The filter is described by a property list, exactly like the .qfilter files in ColorSync Utility.
        let filterDescription: [String: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterType": 1,
            "Name": "Loka Media",
            "FilterData": ["ColorSettings": ["ImageSettings": [
                "Compression Quality": settings.imageQuality,
                "ImageCompression": "ImageJPEGCompress",
                "ImageScaleSettings": [
                    "ImageScaleFactor": 1.0,
                    "ImageScaleInterpolate": true,
                    "ImageSizeMax": settings.maxImagePixels,
                    "ImageSizeMin": 128,
                ],
            ]]],
        ]
        let scratch = FileManager.default.temporaryDirectory
        let token = UUID().uuidString
        let filterURL = scratch.appendingPathComponent("loka-\(token).qfilter")
        let draftURL = scratch.appendingPathComponent("loka-\(token).pdf")
        defer {
            try? FileManager.default.removeItem(at: filterURL)
            try? FileManager.default.removeItem(at: draftURL)
        }
        try PropertyListSerialization.data(fromPropertyList: filterDescription, format: .xml, options: 0).write(to: filterURL)
        guard let filter = QuartzFilter(url: filterURL) else { throw MediaError.failed("Could not set up PDF compression") }

        guard document.write(to: draftURL, withOptions: [PDFDocumentWriteOption(rawValue: "QuartzFilter"): filter]) else {
            throw MediaError.cannotEncode("PDF")
        }
        let bytes = (try? draftURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard bytes > 0 else { throw MediaError.cannotEncode("PDF") }

        // PDFs that are mostly text, or already compressed, can come out larger: keep nothing in that case.
        if originalBytes > 0, bytes >= originalBytes {
            return PDFOutput(originalBytes: originalBytes, bytes: originalBytes, pageCount: document.pageCount, alreadyOptimised: true)
        }
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: draftURL, to: output)
        return PDFOutput(originalBytes: originalBytes, bytes: bytes, pageCount: document.pageCount, alreadyOptimised: false)
    }
}
