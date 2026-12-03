import CoreGraphics
import Foundation
import Quartz

public struct PDFImageSettings: Equatable, Sendable {
    public var format: ImageFormat = .png
    /// Quality for JPEG, WebP and HEIC, 0...1.
    public var quality: Double = 0.9
    /// Resolution of the pictures. 72 matches the page's point size; 300 is print quality.
    public var dpi: Double = 150
    /// Pages to export, such as "1-3, 5". Empty means every page.
    public var pages = ""

    public init() {}
}

/// Turns PDF pages into pictures. Password-protected PDFs are supported: the
/// password is only used to open the document in memory and is never stored.
public enum PDFImages {
    public static let formats: [ImageFormat] = [.png, .jpeg, .webp, .heic]

    public struct Info: Sendable {
        public var pageCount: Int
        /// True when a password is needed before the pages can be read.
        public var isLocked: Bool
    }

    static func open(_ url: URL, password: String?) throws -> PDFDocument {
        guard let document = PDFDocument(url: url) else { throw MediaError.cannotRead(url.lastPathComponent) }
        if document.isLocked {
            guard let password, !password.isEmpty else { throw MediaError.failed("Password required") }
            guard document.unlock(withPassword: password) else { throw MediaError.failed("Wrong password") }
        }
        return document
    }

    /// Page count and lock state. Returns nil when the file is not a readable PDF.
    public static func info(url: URL, password: String? = nil) -> Info? {
        guard let document = PDFDocument(url: url) else { return nil }
        if document.isLocked {
            guard let password, !password.isEmpty, document.unlock(withPassword: password) else {
                return Info(pageCount: 0, isLocked: true)
            }
        }
        return Info(pageCount: document.pageCount, isLocked: false)
    }

    /// First page, for list thumbnails. Nil while the document is still locked.
    public static func thumbnail(url: URL, password: String? = nil, maxPixel: CGFloat) -> CGImage? {
        guard let document = try? open(url, password: password), let page = document.page(at: 0) else { return nil }
        let size = pageSize(page)
        let longest = max(size.width, size.height)
        guard longest > 0 else { return nil }
        return try? render(page, dpi: 72 * Double(maxPixel / longest))
    }

    /// Parses "1-3, 5" into zero-based page indexes. Empty text means all pages.
    public static func pageIndexes(_ text: String, pageCount: Int) throws -> [Int] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return Array(0..<pageCount) }
        let problem = MediaError.failed("Pages: use numbers and ranges such as 1-3, 5. This PDF has \(pageCount) page\(pageCount == 1 ? "" : "s").")
        var chosen = Set<Int>()
        for part in trimmed.split(separator: ",") {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false)
                .map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard bounds.count == 1 || bounds.count == 2, let first = bounds[0], let last = bounds.count == 2 ? bounds[1] : bounds[0],
                  first >= 1, last >= first, last <= pageCount
            else { throw problem }
            chosen.formUnion((first - 1)...(last - 1))
        }
        guard !chosen.isEmpty else { throw problem }
        return chosen.sorted()
    }

    /// Size of the page as displayed, in points (rotation applied).
    static func pageSize(_ page: PDFPage) -> CGSize {
        let box = page.bounds(for: .cropBox)
        return page.rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    public static func render(_ page: PDFPage, dpi: Double) throws -> CGImage {
        let size = pageSize(page)
        let scale = CGFloat(dpi / 72)
        let width = Int((size.width * scale).rounded()), height = Int((size.height * scale).rounded())
        guard width > 0, height > 0 else { throw MediaError.failed("This page has no size") }
        guard width <= 20000, height <= 20000 else { throw MediaError.failed("This page is too large at \(Int(dpi)) dpi. Choose a lower resolution.") }
        guard let ctx = ImageEngine.makeContext(width: width, height: height, opaque: true) else {
            throw MediaError.failed("Not enough memory for this page at \(Int(dpi)) dpi")
        }
        // Paper is white: PDFs do not paint their own background.
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        guard let image = ctx.makeImage() else { throw MediaError.cannotEncode("page") }
        return image
    }

    /// Writes one picture per page into `folder`, named `baseName-01`, `baseName-02`, …
    /// Returns the files written. Stops early, keeping what is done, when `isCancelled` turns true.
    public static func export(input: URL, to folder: URL, baseName: String, settings: PDFImageSettings, password: String? = nil,
                              progress: (Double) -> Void = { _ in }, isCancelled: () -> Bool = { false }) throws -> [URL] {
        let document = try open(input, password: password)
        let indexes = try pageIndexes(settings.pages, pageCount: document.pageCount)
        var encoding = ImageSettings()
        encoding.quality = settings.quality
        encoding.pngLossy = false
        let format: ImageFormat = formats.contains(settings.format) ? settings.format : .png
        let digits = max(2, String(document.pageCount).count)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var written: [URL] = []
        for (step, index) in indexes.enumerated() {
            if isCancelled() { break }
            guard let page = document.page(at: index) else { continue }
            let data = try ImageEngine.encode(try render(page, dpi: settings.dpi), format: format, settings: encoding)
            let number = String(repeating: "0", count: max(0, digits - String(index + 1).count)) + String(index + 1)
            var target = folder.appendingPathComponent("\(baseName)-\(number)").appendingPathExtension(format.fileExtension)
            var copy = 2
            while FileManager.default.fileExists(atPath: target.path) { // never overwrite something already there
                target = folder.appendingPathComponent("\(baseName)-\(number) \(copy)").appendingPathExtension(format.fileExtension)
                copy += 1
            }
            try data.write(to: target, options: .atomic)
            written.append(target)
            progress(Double(step + 1) / Double(indexes.count))
        }
        return written
    }
}
