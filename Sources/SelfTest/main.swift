// Command-line smoke test for MediaCore.
// Usage: swift run -c release SelfTest <output-folder>
// Generates sample media, runs every engine on it, and prints sizes and timings.

import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import CoreText
import MediaCore
import PDFKit
import UniformTypeIdentifiers

let outDir = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory())
    .appendingPathComponent("selftest", isDirectory: true)
try? FileManager.default.removeItem(at: outDir)
try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

var failures = 0

func check(_ condition: Bool, _ message: String) {
    print(condition ? "  ok   \(message)" : "  FAIL \(message)")
    if !condition { failures += 1 }
}

func timed<T>(_ body: () throws -> T) rethrows -> (T, Double) {
    let start = Date()
    let value = try body()
    return (value, Date().timeIntervalSince(start))
}

func kb(_ bytes: Int) -> String { String(format: "%.0f KB", Double(bytes) / 1024) }

/// A photo-like test picture: gradients, noise, shapes; optionally with transparency.
func makeImage(width: Int, height: Int, alpha: Bool) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: (alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    let w = CGFloat(width), h = CGFloat(height)
    if !alpha {
        let colors = [CGColor(srgbRed: 0.1, green: 0.3, blue: 0.7, alpha: 1), CGColor(srgbRed: 1, green: 0.6, blue: 0.3, alpha: 1)] as CFArray
        let gradient = CGGradient(colorsSpace: nil, colors: colors, locations: nil)!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
    }
    var seed: UInt64 = 42
    func random() -> CGFloat {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        return CGFloat((seed >> 33) % 10_000) / 10_000
    }
    for _ in 0..<400 {
        ctx.setFillColor(CGColor(srgbRed: random(), green: random(), blue: random(), alpha: 0.35 + random() * 0.5))
        let size = 20 + random() * w / 8
        ctx.fillEllipse(in: CGRect(x: random() * w - size / 2, y: random() * h - size / 2, width: size, height: size))
    }
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL, type: UTType, quality: Double = 1) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    CGImageDestinationFinalize(dest)
}

func fileSize(_ url: URL) -> Int { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }

// MARK: Images

print("Images")
let photoURL = outDir.appendingPathComponent("photo.jpg")
let pngURL = outDir.appendingPathComponent("graphic.png")
write(makeImage(width: 3000, height: 2000, alpha: false), to: photoURL, type: .jpeg, quality: 0.98)
write(makeImage(width: 1600, height: 1200, alpha: true), to: pngURL, type: .png)

do {
    var settings = ImageSettings()
    let (jpeg, t1) = try timed { try ImageEngine.process(url: photoURL, settings: settings) }
    try jpeg.data.write(to: outDir.appendingPathComponent("photo-min.jpg"))
    check(jpeg.data.count < jpeg.originalBytes && jpeg.width == 3000,
          "JPEG \(kb(jpeg.originalBytes)) → \(kb(jpeg.data.count)) in \(Int(t1 * 1000)) ms")

    let (png, t2) = try timed { try ImageEngine.process(url: pngURL, settings: settings) }
    try png.data.write(to: outDir.appendingPathComponent("graphic-min.png"))
    let decoded = ImageEngine.loadImage(url: outDir.appendingPathComponent("graphic-min.png"))
    check(png.data.count < png.originalBytes / 2 && decoded?.width == 1600 && decoded?.height == 1200,
          "PNG quantised \(kb(png.originalBytes)) → \(kb(png.data.count)) in \(Int(t2 * 1000)) ms, decodes back")

    settings.pngColors = 16
    let small = try ImageEngine.process(url: pngURL, settings: settings)
    try small.data.write(to: outDir.appendingPathComponent("graphic-16.png"))
    check(small.data.count < png.data.count && ImageEngine.loadImage(url: outDir.appendingPathComponent("graphic-16.png")) != nil,
          "PNG 16 colours (4-bit) → \(kb(small.data.count))")

    settings = ImageSettings()
    settings.resizeMode = .longEdge
    settings.resizePixels = 1200
    settings.format = .heic
    let (heic, t3) = try timed { try ImageEngine.process(url: photoURL, settings: settings) }
    check(heic.width == 1200 && heic.height == 800 && heic.fileExtension == "heic",
          "Resize to 1200 px + HEIC → \(heic.width)×\(heic.height), \(kb(heic.data.count)) in \(Int(t3 * 1000)) ms")

    settings = ImageSettings()
    settings.format = .jpeg
    let flattened = try ImageEngine.process(url: pngURL, settings: settings)
    check(flattened.fileExtension == "jpg", "Transparent PNG → JPEG flattens (\(kb(flattened.data.count)))")

    settings = ImageSettings()
    settings.format = .webp
    let (webp, t4) = try timed { try ImageEngine.process(url: photoURL, settings: settings) }
    let webpURL = outDir.appendingPathComponent("photo.webp")
    try webp.data.write(to: webpURL)
    let webpBack = ImageEngine.loadImage(url: webpURL)
    check(webp.fileExtension == "webp" && webpBack?.width == 3000 && webpBack?.height == 2000 && webp.data.count < webp.originalBytes,
          "JPEG → WebP \(kb(webp.originalBytes)) → \(kb(webp.data.count)) in \(Int(t4 * 1000)) ms, decodes back")

    let alphaWebP = try ImageEngine.process(url: pngURL, settings: settings)
    let alphaURL = outDir.appendingPathComponent("graphic.webp")
    try alphaWebP.data.write(to: alphaURL)
    let alphaBack = ImageEngine.loadImage(url: alphaURL)
    check(alphaBack?.width == 1600 && alphaBack.map { $0.alphaInfo != .none && $0.alphaInfo != .noneSkipLast && $0.alphaInfo != .noneSkipFirst } == true,
          "Transparent PNG → WebP keeps transparency (\(kb(alphaWebP.data.count)))")

    settings.quality = 1
    let lossless = try ImageEngine.process(url: pngURL, settings: settings)
    check(lossless.data.count > alphaWebP.data.count, "WebP at 100% is lossless (\(kb(lossless.data.count)))")

    settings = ImageSettings()
    settings.format = .jpeg
    let fromWebP = try ImageEngine.process(url: webpURL, settings: settings)
    check(fromWebP.fileExtension == "jpg" && fromWebP.width == 3000, "WebP → JPEG")

    if let base = ImageEngine.loadImage(url: photoURL, maxPixel: 600) { // 600 × 400
        let right = ImageEngine.rotated(base, clockwise: true)
        let cropped = ImageEngine.cropped(base, to: CGRect(x: 100, y: 50, width: 300, height: 200))
        check(right?.width == 400 && right?.height == 600, "Rotate 90° swaps dimensions")
        check(cropped?.width == 300 && cropped?.height == 200, "Crop to 300 × 200")
        var mark = Annotation(kind: .line, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 600, y: 400))
        mark = AnnotationRenderer.rotated(mark, clockwise: true, imageSize: CGSize(width: 600, height: 400))
        check(mark.start == CGPoint(x: 400, y: 0) && mark.end == CGPoint(x: 0, y: 600), "Annotations follow a rotation")
    }

    // Re-compressing our own output must never grow the file.
    settings = ImageSettings()
    settings.quality = 1
    let again = try ImageEngine.process(url: outDir.appendingPathComponent("photo-min.jpg"), settings: settings)
    check(again.data.count <= fileSize(outDir.appendingPathComponent("photo-min.jpg")), "Never larger than the source (kept original: \(again.keptOriginal))")
} catch {
    check(false, "image pipeline threw \(error)")
}

// MARK: PDF

print("PDF")
do {
    func writePDF(_ url: URL, pages: Int, withPictures: Bool) {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = CGContext(url as CFURL, mediaBox: &box, nil)!
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for page in 0..<pages {
            pdf.beginPDFPage(nil)
            if withPictures {
                pdf.draw(makeImage(width: 2400, height: 1600, alpha: false), in: CGRect(x: 56, y: 380, width: 500, height: 333))
            }
            for row in 0..<(withPictures ? 1 : 30) {
                let line = CTLineCreateWithAttributedString(NSAttributedString(
                    string: "Loka Media PDF test, page \(page + 1), line \(row + 1). This sentence must stay selectable.",
                    attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
                pdf.textPosition = CGPoint(x: 56, y: 330 + (withPictures ? 0 : 400) - CGFloat(row) * 20)
                CTLineDraw(line, pdf)
            }
            pdf.endPDFPage()
        }
        pdf.closePDF()
    }
    let pdfURL = outDir.appendingPathComponent("sample.pdf")
    writePDF(pdfURL, pages: 3, withPictures: true)

    var settings = PDFSettings()
    let balancedURL = outDir.appendingPathComponent("sample-balanced.pdf")
    let (balanced, t) = try timed { try PDFCompressor.compress(input: pdfURL, output: balancedURL, settings: settings) }
    let reopened = PDFDocument(url: balancedURL)
    check(!balanced.alreadyOptimised && balanced.bytes < balanced.originalBytes / 2 && reopened?.pageCount == 3
        && (reopened?.page(at: 2)?.string ?? "").contains("must stay selectable"),
          "PDF \(kb(balanced.originalBytes)) → \(kb(balanced.bytes)) in \(Int(t * 1000)) ms, 3 pages, text still selectable")

    settings.preset = .small
    let smallURL = outDir.appendingPathComponent("sample-small.pdf")
    let small = try PDFCompressor.compress(input: pdfURL, output: smallURL, settings: settings)
    settings.preset = .high
    let high = try PDFCompressor.compress(input: pdfURL, output: outDir.appendingPathComponent("sample-high.pdf"), settings: settings)
    check(small.bytes < balanced.bytes && balanced.bytes < high.bytes && high.bytes < high.originalBytes,
          "Presets order as expected: high \(kb(high.bytes)), balanced \(kb(balanced.bytes)), smallest \(kb(small.bytes))")

    // A PDF with nothing to shrink must never come out bigger.
    let textURL = outDir.appendingPathComponent("text-only.pdf"), textOut = outDir.appendingPathComponent("text-only-compressed.pdf")
    writePDF(textURL, pages: 2, withPictures: false)
    let text = try PDFCompressor.compress(input: textURL, output: textOut, settings: PDFSettings())
    check(text.bytes <= text.originalBytes && (text.alreadyOptimised == !FileManager.default.fileExists(atPath: textOut.path)),
          "Text-only PDF never grows (\(kb(text.originalBytes)) → \(kb(text.bytes)), skipped: \(text.alreadyOptimised))")

    // Re-compressing our own output must not grow it either.
    let again = try PDFCompressor.compress(input: smallURL, output: outDir.appendingPathComponent("sample-small-again.pdf"), settings: settings)
    check(again.bytes <= again.originalBytes, "Re-compressing an already small PDF never grows it (skipped: \(again.alreadyOptimised))")
} catch {
    check(false, "PDF threw \(error)")
}

// MARK: PDF to image

print("PDF to image")
do {
    /// Share of pixels that are not white, to tell a rendered page from a blank one.
    func ink(_ image: CGImage) -> Double {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        var dark = 0
        for i in stride(from: 0, to: px.count, by: 4) where px[i] < 235 || px[i + 1] < 235 || px[i + 2] < 235 { dark += 1 }
        return Double(dark) / Double(image.width * image.height)
    }
    let source = outDir.appendingPathComponent("sample.pdf")
    var settings = PDFImageSettings()
    let (pages, t) = try timed { try PDFImages.export(input: source, to: outDir.appendingPathComponent("pages-png"), baseName: "sample", settings: settings) }
    let first = pages.first.flatMap { ImageEngine.loadImage(url: $0) }
    check(pages.count == 3 && pages.first?.lastPathComponent == "sample-01.png" && first?.width == 1275 && first?.height == 1650
        && first.map(ink) ?? 0 > 0.15,
          "3 pages → PNG at 150 dpi (1275×1650) in \(Int(t * 1000)) ms, \(Int((first.map(ink) ?? 0) * 100))% of the page is drawn")

    settings.format = .jpeg
    settings.dpi = 72
    settings.pages = "2-3"
    let some = try PDFImages.export(input: source, to: outDir.appendingPathComponent("pages-jpg"), baseName: "sample", settings: settings)
    let small = some.first.flatMap { ImageEngine.loadImage(url: $0) }
    check(some.map(\.lastPathComponent) == ["sample-02.jpg", "sample-03.jpg"] && small?.width == 612 && small?.height == 792,
          "Page range 2-3 → JPEG at 72 dpi (612×792)")

    settings.pages = "2, 9"
    var rejected = false
    do { _ = try PDFImages.export(input: source, to: outDir.appendingPathComponent("pages-bad"), baseName: "x", settings: settings) } catch { rejected = true }
    check(rejected && (try? PDFImages.pageIndexes(" 3 , 1-2 ", pageCount: 3)) == [0, 1, 2], "Page ranges are parsed, and a page that does not exist is rejected")

    // A rotated page must come out rotated, not cropped or blank.
    settings.pages = "1"
    let turned = PDFDocument(url: source)!
    turned.page(at: 0)!.rotation = 90
    let turnedURL = outDir.appendingPathComponent("rotated.pdf")
    turned.write(to: turnedURL)
    let landscape = try PDFImages.export(input: turnedURL, to: outDir.appendingPathComponent("pages-rotated"), baseName: "rotated", settings: settings)
        .first.flatMap { ImageEngine.loadImage(url: $0) }
    let upright = try PDFImages.export(input: source, to: outDir.appendingPathComponent("pages-upright"), baseName: "upright", settings: settings)
        .first.flatMap { ImageEngine.loadImage(url: $0) }
    check(landscape?.width == 792 && landscape?.height == 612 && abs((landscape.map(ink) ?? 0) - (upright.map(ink) ?? 1)) < 0.03,
          "Rotated page → 792×612 with the same content (\(Int((landscape.map(ink) ?? 0) * 100))% vs \(Int((upright.map(ink) ?? 0) * 100))% drawn)")

    // Password-protected PDF.
    let lockedURL = outDir.appendingPathComponent("locked.pdf")
    PDFDocument(url: source)!.write(to: lockedURL, withOptions: [.userPasswordOption: "open-sesame", .ownerPasswordOption: "owner-pass"])
    settings.pages = ""
    func attempt(_ password: String?) -> String {
        do {
            let files = try PDFImages.export(input: lockedURL, to: outDir.appendingPathComponent("pages-locked-\(password ?? "none")"),
                                             baseName: "locked", settings: settings, password: password)
            return "\(files.count) files"
        } catch {
            return error.localizedDescription
        }
    }
    check(PDFImages.info(url: lockedURL)?.isLocked == true && PDFImages.info(url: lockedURL, password: "nope")?.isLocked == true
        && PDFImages.info(url: lockedURL, password: "open-sesame")?.pageCount == 3,
          "Locked PDF is detected; only the right password opens it")
    check(attempt(nil) == "Password required" && attempt("nope") == "Wrong password" && attempt("open-sesame") == "3 files",
          "Export: no password → \"\(attempt(nil))\", wrong → \"\(attempt("nope"))\", right → 3 files")
} catch {
    check(false, "PDF to image threw \(error)")
}

// MARK: Unlock PDF

print("Unlock PDF")
do {
    let source = outDir.appendingPathComponent("sample.pdf"), locked = outDir.appendingPathComponent("locked.pdf")
    // Opens freely, but a permissions password restricts it.
    let restricted = outDir.appendingPathComponent("restricted.pdf")
    PDFDocument(url: source)!.write(to: restricted, withOptions: [.ownerPasswordOption: "owner-pass"])
    check(PDFUnlocker.protection(of: source) == .unprotected && PDFUnlocker.protection(of: locked) == .locked
        && PDFUnlocker.protection(of: restricted) == .restricted, "Protection is recognised: none, locked, restricted")

    let unlockedURL = outDir.appendingPathComponent("locked-unlocked.pdf")
    let pages = try PDFUnlocker.unlock(input: locked, output: unlockedURL, password: "open-sesame")
    let opened = PDFDocument(url: unlockedURL)
    check(pages == 3 && opened?.isEncrypted == false && opened?.isLocked == false
        && (opened?.page(at: 1)?.string ?? "").contains("must stay selectable")
        && abs(fileSize(unlockedURL) - fileSize(source)) < fileSize(source) / 20,
          "Locked PDF → unprotected copy: 3 pages, text selectable, \(kb(fileSize(locked))) → \(kb(fileSize(unlockedURL))) (nothing recompressed)")

    let viaOwner = outDir.appendingPathComponent("locked-unlocked-owner.pdf")
    try PDFUnlocker.unlock(input: locked, output: viaOwner, password: "owner-pass")
    check(PDFUnlocker.protection(of: viaOwner) == .unprotected, "The permissions password also unlocks a locked PDF")

    let freedURL = outDir.appendingPathComponent("restricted-unlocked.pdf")
    let wrongAccepted = PDFUnlocker.accepts(url: restricted, password: "nope") || PDFUnlocker.accepts(url: restricted, password: "open-sesame")
    try PDFUnlocker.unlock(input: restricted, output: freedURL, password: "owner-pass")
    check(!wrongAccepted && PDFUnlocker.protection(of: freedURL) == .unprotected,
          "Restricted PDF: only its permissions password lifts the restrictions")

    func failure(_ url: URL, _ password: String) -> String {
        do {
            try PDFUnlocker.unlock(input: url, output: outDir.appendingPathComponent("should-not-exist.pdf"), password: password)
            return "no error"
        } catch {
            return error.localizedDescription
        }
    }
    check(failure(locked, "nope") == "Wrong password" && failure(restricted, "nope") == "Wrong permissions password"
        && failure(source, "x") == "This PDF is not protected" && failure(locked, "") == "Password required"
        && !FileManager.default.fileExists(atPath: outDir.appendingPathComponent("should-not-exist.pdf").path)
        && PDFUnlocker.protection(of: locked) == .locked,
          "Wrong or missing passwords are refused, nothing is written, and the original stays locked")
} catch {
    check(false, "Unlock PDF threw \(error)")
}

// MARK: Image to PDF

print("Image to PDF")
do {
    /// Pixels of an image drawn over white, for comparing a PDF page with the picture it came from.
    func pixels(_ image: CGImage) -> [UInt8] {
        var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
        px.withUnsafeMutableBytes { buf in
            let ctx = CGContext(data: buf.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.setFillColor(CGColor(gray: 1, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return px
    }
    /// Average difference per colour value (0...255) between a PDF page at 72 dpi and a picture.
    func difference(_ url: URL, page: Int, _ picture: URL) throws -> Double {
        guard let pdfPage = PDFDocument(url: url)?.page(at: page), let original = ImageEngine.loadImage(url: picture) else { return 255 }
        let a = pixels(try PDFImages.render(pdfPage, dpi: 72)), b = pixels(original)
        guard a.count == b.count else { return 255 }
        var total = 0
        for i in a.indices { total += abs(Int(a[i]) - Int(b[i])) }
        return Double(total) / Double(a.count)
    }
    func pageSize(_ url: URL, _ page: Int) -> CGSize? { PDFDocument(url: url)?.page(at: page)?.bounds(for: .mediaBox).size }

    let photo = ImageEngine.pixelSize(of: photoURL)!, graphic = ImageEngine.pixelSize(of: pngURL)!
    var settings = ImagePDFSettings()
    let combined = outDir.appendingPathComponent("images.pdf")
    let (count, t) = try timed { try ImagesToPDF.write(images: [photoURL, pngURL], to: combined, settings: settings) }
    let photoDiff = try difference(combined, page: 0, photoURL), graphicDiff = try difference(combined, page: 1, pngURL)
    check(count == 2 && PDFDocument(url: combined)?.pageCount == 2
        && pageSize(combined, 0) == CGSize(width: photo.width, height: photo.height)
        && pageSize(combined, 1) == CGSize(width: graphic.width, height: graphic.height),
          "Two images → one PDF, each page the size of its picture, in \(Int(t * 1000)) ms (\(kb(fileSize(combined))))")
    check(photoDiff < 6 && graphicDiff < 6,
          "Pages show the pictures (average difference \(String(format: "%.2f", photoDiff)) and \(String(format: "%.2f", graphicDiff)) of 255)")

    // A JPEG must go in as it is, not be compressed a second time or stored uncompressed.
    let onlyPhoto = outDir.appendingPathComponent("photo-as-is.pdf")
    settings.lossless = true
    try ImagesToPDF.write(images: [photoURL], to: onlyPhoto, settings: settings)
    let overhead = fileSize(onlyPhoto) - fileSize(photoURL)
    try check(overhead > 0 && overhead < 20_000 && difference(onlyPhoto, page: 0, photoURL) < 1.5,
              "Original quality embeds a JPEG untouched (\(kb(fileSize(photoURL))) JPEG → \(kb(fileSize(onlyPhoto))) PDF)")
    settings.lossless = false
    settings.quality = 1
    let best = outDir.appendingPathComponent("photo-best.pdf")
    try ImagesToPDF.write(images: [photoURL], to: best, settings: settings)
    check(fileSize(best) <= fileSize(onlyPhoto), "Re-compressing a JPEG at 100% never makes it bigger (\(kb(fileSize(best))))")

    let exact = outDir.appendingPathComponent("graphic-exact.pdf"), small = outDir.appendingPathComponent("graphic-small.pdf")
    settings.lossless = true
    try ImagesToPDF.write(images: [pngURL], to: exact, settings: settings)
    settings.lossless = false
    settings.quality = 0.5
    try ImagesToPDF.write(images: [pngURL], to: small, settings: settings)
    try check(difference(exact, page: 0, pngURL) < 1.5 && fileSize(small) < fileSize(exact),
              "PNG: original quality keeps the pixels (\(kb(fileSize(exact)))), 50% quality is smaller (\(kb(fileSize(small))))")

    // Fixed page size with margins: the page turns to suit the picture, which stays inside the margins.
    settings = ImagePDFSettings()
    settings.pageSize = .a4
    settings.margin = 36
    let a4 = outDir.appendingPathComponent("images-a4.pdf")
    try ImagesToPDF.write(images: [photoURL, pngURL], to: a4, settings: settings)
    let wide = ImagesToPDF.layout(pixelWidth: 1600, pixelHeight: 900, settings: settings)
    let tall = ImagesToPDF.layout(pixelWidth: 900, pixelHeight: 1600, settings: settings)
    settings.orientation = .portrait
    let forced = ImagesToPDF.layout(pixelWidth: 1600, pixelHeight: 900, settings: settings)
    let expected = photo.width > photo.height ? CGSize(width: 842, height: 595) : CGSize(width: 595, height: 842)
    func insideMargins(_ place: (page: CGSize, image: CGRect), aspect: CGFloat) -> Bool {
        let room = CGRect(origin: .zero, size: place.page).insetBy(dx: 35.99, dy: 35.99)
        let ratio: CGFloat = place.image.width / place.image.height
        return room.contains(place.image) && abs(ratio - aspect) < 0.001
    }
    let landscapeA4 = CGSize(width: 842, height: 595), portraitA4 = CGSize(width: 595, height: 842)
    let pagesTurn: Bool = pageSize(a4, 0) == expected && wide.page == landscapeA4 && tall.page == portraitA4 && forced.page == portraitA4
    let kept: Bool = insideMargins(wide, aspect: 1600.0 / 900) && insideMargins(tall, aspect: 900.0 / 1600) && insideMargins(forced, aspect: 1600.0 / 900)
    check(pagesTurn && kept,
          "A4 with margins: landscape for wide pictures, portrait for tall ones, picture kept inside the margins in proportion")
    let retina = ImagesToPDF.layout(pixelWidth: 2000, pixelHeight: 1000, dpi: 144, settings: ImagePDFSettings())
    let huge = ImagesToPDF.layout(pixelWidth: 40000, pixelHeight: 20000, settings: ImagePDFSettings())
    check(retina.page == CGSize(width: 1000, height: 500) && huge.page == CGSize(width: 14400, height: 7200),
          "A 144 dpi picture gets a page half its pixel size; an enormous one is held to the PDF page limit")

    // A photo taken sideways (EXIF rotation) must come out upright.
    let sideways = outDir.appendingPathComponent("sideways.jpg")
    let dest = CGImageDestinationCreateWithURL(sideways as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, makeImage(width: 300, height: 200, alpha: false), [kCGImagePropertyOrientation: 6] as CFDictionary)
    CGImageDestinationFinalize(dest)
    let turned = outDir.appendingPathComponent("sideways.pdf")
    for lossless in [false, true] {
        settings = ImagePDFSettings()
        settings.lossless = lossless
        try ImagesToPDF.write(images: [sideways], to: turned, settings: settings)
        try check(pageSize(turned, 0) == CGSize(width: 200, height: 300) && difference(turned, page: 0, sideways) < 6,
                  "Sideways photo comes out upright, 200×300 (\(lossless ? "original quality" : "compressed"))")
    }

    // Failures leave nothing behind.
    let broken = outDir.appendingPathComponent("broken.pdf")
    var failed = false, cancelled = false
    do { try ImagesToPDF.write(images: [photoURL, outDir.appendingPathComponent("missing.png")], to: broken, settings: settings) } catch { failed = true }
    do { try ImagesToPDF.write(images: [photoURL], to: broken, settings: settings, isCancelled: { true }) } catch { cancelled = true }
    check(failed && cancelled && !FileManager.default.fileExists(atPath: broken.path),
          "An unreadable image or a cancel stops the PDF and leaves no file")
} catch {
    check(false, "Image to PDF threw \(error)")
}

// MARK: JSON

print("JSON")
do {
    let sample = #"{"orders":[{"id":12345678901234567890,"customer":{"name":"Ana \"Ace\" Li","city":"São Paulo"},"total":19.90,"paid":true,"tags":["new","vip"],"note":null},{"id":2,"customer":{"name":"Budi, Jr.","city":"Denpasar"},"total":5,"paid":false,"tags":[],"note":"line one\nline two","extra":{"a":[{"b":1}]}}],"count":2}"#
    let value = try JSONTools.parse(sample)

    let pretty = JSONTools.format(value, indent: "  ")
    try check(pretty.hasPrefix("{\n  \"orders\": [\n    {\n      \"id\": 12345678901234567890,\n      \"customer\": {\n        \"name\": \"Ana \\\"Ace\\\" Li\",")
        && pretty.contains("\"total\": 19.90,") && pretty.contains("\"tags\": []") && pretty.hasSuffix("\n  \"count\": 2\n}"),
          "Beautify keeps key order and numbers exactly as written (long ID, 19.90)")
    try check(JSONTools.format(value, indent: nil) == sample && (try JSONTools.parse(pretty)) == value, "Minify reproduces the original, and beautified text parses back to the same data")
    try check(JSONTools.format(try JSONTools.parse(#"{"b":1,"a":{"d":2,"c":3}}"#), indent: nil, sortKeys: true) == #"{"a":{"c":3,"d":2},"b":1}"#, "Sort keys, including nested ones")

    func failure(_ text: String) -> String {
        do {
            _ = try JSONTools.parse(text)
            return "no error"
        } catch {
            return error.localizedDescription
        }
    }
    try check(failure("{\n  \"a\": 1,\n}") == "Line 3, column 1: Trailing comma before '}'"
        && failure("{'a': 1}") == "Line 1, column 2: Expected a property name in double quotes"
        && failure("[1, 2") == "Line 1, column 6: This list is never closed with ']'"
        && failure("{\"a\": 01}").contains("cannot start with a zero") && failure("{} x").contains("after the end") && failure("  ").contains("nothing to read"),
          "Errors say what is wrong and where: \"\(failure("{\n  \"a\": 1,\n}"))\"")

    let tricky = "He said \"hi\"\tthen left.\nPath: C:\\temp\\ café 😀"
    let encoded = JSONTools.encodeString(tricky)
    try check(encoded == #""He said \"hi\"\tthen left.\nPath: C:\\temp\\ café 😀""# && (try JSONTools.decodeString(encoded)) == tricky,
          "Encode escapes quotes, tabs, line breaks and backslashes; decode restores the text")
    let ascii = JSONTools.encodeString("café 😀", escapeNonASCII: true)
    try check(ascii == #""caf\u00e9 \ud83d\ude00""# && (try JSONTools.decodeString(ascii)) == "café 😀"
        && (try JSONTools.decodeString(#"line one\nline two"#)) == "line one\nline two",
          "Non-ASCII can be written as \\u escapes (emoji as a pair) and read back; decode works without the outer quotes")
    // JSON inside a JSON string, as APIs and logs often carry it.
    let wrapped = JSONTools.encodeString(JSONTools.format(value, indent: nil))
    try check((try JSONTools.parse(try JSONTools.decodeString(wrapped))) == value, "A JSON document encoded as a string decodes back to the same JSON")

    let table = JSONTools.table(from: value)
    try check(table.source == "orders" && table.headers == ["id", "customer.name", "customer.city", "total", "paid", "tags", "note", "extra.a"]
        && table.rows.count == 2 && table.rows[0][5] == .text("new, vip") && table.rows[0][6] == .empty && table.rows[0][7] == .empty
        && table.rows[1][7] == .text(#"[{"b":1}]"#),
          "Table: rows found under \"orders\", nested objects flattened to customer.name, missing values left empty")
    let csv = JSONTools.csvText(table)
    try check(csv.hasPrefix("id,customer.name,customer.city,total,paid,tags,note,extra.a\r\n12345678901234567890,\"Ana \"\"Ace\"\" Li\",São Paulo,19.90,true,\"new, vip\",,\r\n")
        && csv.contains("2,\"Budi, Jr.\",Denpasar,5,false,,\"line one\nline two\",\"[{\"\"b\"\":1}]\"\r\n"),
          "CSV quotes commas, quotes and line breaks correctly")
    try check(JSONTools.csvText(table, delimiter: ";").hasPrefix("id;customer.name;") && JSONTools.csv(table).prefix(3) == Data([0xEF, 0xBB, 0xBF])
        && JSONTools.csv(table, bom: false).first == UInt8(ascii: "i"), "CSV delimiter and the Excel text marker are optional")
    try check(JSONTools.table(from: try JSONTools.parse("[1, \"two\", null]")).headers == ["value"]
        && JSONTools.table(from: try JSONTools.parse(#"{"a":1,"b":{"c":2}}"#)).rows == [[.number("1"), .number("2")]]
        && JSONTools.table(from: try JSONTools.parse(#"{"a":{"c":2}}"#), flatten: false).rows == [[.text(#"{"c":2}"#)]],
          "A plain list becomes one column, a single object one row, and flattening can be turned off")

    // An object of records keyed by ID (the shape Firebase exports). Made-up values.
    let keyedText = #"{"-Kx01":{"date":"2026-01-05","method":"sms","text":"Order 1, total Rp 50.000","time":"18:38:37","to":"080000000001"},"-Kx02":{"date":"2026-01-05","method":"sms","text":"Order 2","time":"18:40:39","to":"080000000002"},"-Kx03":{"date":"2026-01-06","method":"email","text":"Thanks, see you again.","time":"09:00:00","to":"080000000003","note":"vip"}}"#
    let keyed = JSONTools.table(from: try JSONTools.parse(keyedText))
    try check(keyed.keyColumn == "id" && keyed.headers == ["id", "date", "method", "text", "time", "to", "note"] && keyed.rows.count == 3
        && keyed.rows[0] == [.text("-Kx01"), .text("2026-01-05"), .text("sms"), .text("Order 1, total Rp 50.000"), .text("18:38:37"), .text("080000000001"), .empty]
        && keyed.rows[2][0] == .text("-Kx03") && keyed.rows[2][6] == .text("vip"),
          "Object keyed by ID → one row per key: id, date, method, text, time, to")
    try check(JSONTools.csvText(keyed).hasPrefix("id,date,method,text,time,to,note\r\n-Kx01,2026-01-05,sms,\"Order 1, total Rp 50.000\",18:38:37,080000000001,\r\n"),
          "…and as CSV, with the leading zero of the phone number intact")
    try check(JSONTools.table(from: try JSONTools.parse(#"{"a":{"id":7,"v":1},"b":{"id":8,"v":2}}"#)).headers == ["key", "id", "v"]
        && JSONTools.table(from: try JSONTools.parse(#"{"database":{"host":"x","port":5432},"cache":{"ttl":60},"log":{"level":"info"}}"#)).rows.count == 1
        && JSONTools.table(from: try JSONTools.parse(#"{"only":{"a":1}}"#)).headers == ["only.a"],
          "Records that already have an id get a key column instead; unrelated settings objects stay one row")
    try JSONTools.xlsx(keyed).write(to: outDir.appendingPathComponent("keyed.xlsx"))

    let xlsxURL = outDir.appendingPathComponent("orders.xlsx")
    let xlsx = try JSONTools.xlsx(table, sheetName: "Orders: 2026/Q4")
    try xlsx.write(to: xlsxURL)
    try JSONTools.csv(table).write(to: outDir.appendingPathComponent("orders.csv"))
    try check(xlsx.prefix(4) == Data([0x50, 0x4B, 0x03, 0x04]) && xlsx.count > 800, "Excel workbook written (\(xlsx.count) bytes): \(xlsxURL.lastPathComponent)")

    // A bigger table, for speed.
    let big = "[" + (0..<20000).map { #"{"id":\#($0),"name":"Item \#($0)","price":\#(Double($0) * 1.5),"active":\#($0 % 2 == 0)}"# }.joined(separator: ",") + "]"
    let ((bigTable, bigXLSX), seconds) = try timed { () -> (JSONTable, Data) in
        let t = JSONTools.table(from: try JSONTools.parse(big))
        return (t, try JSONTools.xlsx(t))
    }
    try bigXLSX.write(to: outDir.appendingPathComponent("big.xlsx"))
    try check(bigTable.rows.count == 20000 && bigTable.headers.count == 4, "20,000 rows parsed and written to Excel in \(Int(seconds * 1000)) ms (\(kb(bigXLSX.count)))")
} catch {
    try check(false, "JSON threw \(error)")
}

// MARK: Background removal

print("Background removal")
do {
    // A system sample photo with a clear subject.
    let subject = URL(fileURLWithPath: "/Library/User Pictures/Animals/Parrot.heic")
    if let base = ImageEngine.loadImage(url: subject) {
        let (cut, t) = try timed { try BackgroundRemover.cutout(base) }
        var px = [UInt8](repeating: 0, count: cut.width * cut.height * 4)
        px.withUnsafeMutableBytes { buf in
            CGContext(data: buf.baseAddress, width: cut.width, height: cut.height, bitsPerComponent: 8, bytesPerRow: cut.width * 4,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                .draw(cut, in: CGRect(x: 0, y: 0, width: cut.width, height: cut.height))
        }
        var clear = 0, solid = 0
        for i in stride(from: 3, to: px.count, by: 4) {
            if px[i] == 0 { clear += 1 } else if px[i] == 255 { solid += 1 }
        }
        let total = cut.width * cut.height
        check(cut.width == base.width && clear > total / 20 && solid > total / 20,
              "Subject cut out of \(base.width)×\(base.height) in \(Int(t * 1000)) ms: \(clear * 100 / total)% transparent, \(solid * 100 / total)% subject")

        var settings = ImageSettings()
        settings.format = .png
        settings.pngLossy = false
        var removal = BackgroundRemovalSettings()
        removal.trimToSubject = true
        let trimmed = try ImageEngine.process(url: subject, settings: settings, background: removal)
        try trimmed.data.write(to: outDir.appendingPathComponent("parrot-cutout.png"))
        check(trimmed.width < base.width || trimmed.height < base.height, "Trim to subject → \(trimmed.width)×\(trimmed.height) PNG")

        removal = BackgroundRemovalSettings()
        removal.fill = RGBAColor(r: 0.1, g: 0.45, b: 0.9)
        settings.format = .jpeg
        let filled = try ImageEngine.process(url: subject, settings: settings, background: removal)
        try filled.data.write(to: outDir.appendingPathComponent("parrot-blue.jpg"))
        check(filled.fileExtension == "jpg" && filled.width == base.width, "Solid colour background → JPEG")
    } else {
        print("  skip (no sample photo with a clear subject on this system)")
    }
} catch {
    check(false, "background removal threw \(error)")
}

// MARK: Watermark

print("Watermark")
do {
    var mark = WatermarkSettings()
    mark.text = "© Loka Media"
    var settings = ImageSettings()
    settings.format = .jpeg
    settings.quality = 0.9
    settings.resizeMode = .longEdge
    settings.resizePixels = 1500
    let text = try ImageEngine.process(url: photoURL, settings: settings, watermark: mark)
    try text.data.write(to: outDir.appendingPathComponent("watermark-text.jpg"))
    check(text.width == 1500, "Text watermark, bottom right")

    mark.tiled = true
    mark.rotation = 30
    mark.size = 0.2
    mark.opacity = 0.35
    let tiled = try ImageEngine.process(url: photoURL, settings: settings, watermark: mark)
    try tiled.data.write(to: outDir.appendingPathComponent("watermark-tiled.jpg"))
    check(tiled.data.count > 0, "Tiled, rotated watermark")

    mark = WatermarkSettings()
    mark.kind = .image
    mark.imageURL = pngURL
    mark.position = .topLeft
    mark.size = 0.2
    let logo = try ImageEngine.process(url: photoURL, settings: settings, watermark: mark)
    try logo.data.write(to: outDir.appendingPathComponent("watermark-logo.jpg"))
    check(logo.data.count > 0, "Image (logo) watermark, top left")
} catch {
    check(false, "watermark threw \(error)")
}

// MARK: Annotations

print("Annotations")
do {
    let base = ImageEngine.loadImage(url: photoURL, maxPixel: 1500)!
    var arrow = Annotation(kind: .arrow, start: CGPoint(x: 200, y: 700), end: CGPoint(x: 600, y: 400))
    arrow.lineWidth = 12
    var box = Annotation(kind: .rectangle, start: CGPoint(x: 650, y: 250), end: CGPoint(x: 1100, y: 550))
    box.lineWidth = 8
    box.color = RGBAColor(r: 1, g: 0.8, b: 0)
    var circle = Annotation(kind: .ellipse, start: CGPoint(x: 1150, y: 600), end: CGPoint(x: 1400, y: 850))
    circle.color = RGBAColor(r: 0.2, g: 0.8, b: 0.4)
    circle.lineWidth = 8
    var label = Annotation(kind: .text, start: CGPoint(x: 120, y: 760))
    label.text = "Turn left here\nthen go straight"
    label.fontSize = 56
    label.textBackground = true
    var plain = Annotation(kind: .text, start: CGPoint(x: 680, y: 150))
    plain.text = "Plain text"
    plain.fontSize = 64
    plain.color = .white
    var badge = Annotation(kind: .badge, start: CGPoint(x: 200, y: 200))
    badge.text = "1"
    badge.fontSize = 48
    var pen = Annotation(kind: .pen, start: CGPoint(x: 300, y: 900))
    pen.points = (0..<60).map { CGPoint(x: 300 + CGFloat($0) * 10, y: 900 + sin(CGFloat($0) / 4) * 30) }
    pen.color = .white
    let annotations = [arrow, box, circle, label, plain, badge, pen]
    let rendered = AnnotationRenderer.render(image: base, annotations: annotations)!
    try ImageEngine.encode(rendered, format: .jpeg, settings: ImageSettings())
        .write(to: outDir.appendingPathComponent("annotated.jpg"))
    check(rendered.width == base.width, "Rendered 7 annotations")
    check(AnnotationRenderer.hitTest(arrow, at: CGPoint(x: 400, y: 550), tolerance: 8)
        && !AnnotationRenderer.hitTest(arrow, at: CGPoint(x: 400, y: 300), tolerance: 8), "Arrow hit testing")
    check(AnnotationRenderer.bounds(of: label).width > 300, "Text bounds measured")
}

// MARK: Video

print("Video")

func makeTestVideo(at url: URL) async throws {
    let silent = outDir.appendingPathComponent("silent.mov")
    let writer = try AVAssetWriter(outputURL: silent, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 1920, AVVideoHeightKey: 1080,
        AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 20_000_000],
    ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 1920, kCVPixelBufferHeightKey as String: 1080,
    ])
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<180 { // 3 s at 60 fps
        while !input.isReadyForMoreMediaData { usleep(1000) }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
        guard let buffer else { continue }
        CVPixelBufferLockBaseAddress(buffer, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 1920, height: 1080, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.4, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 1920, height: 1080))
        for i in 0..<40 {
            let t = CGFloat(frame) / 60 + CGFloat(i)
            ctx.setFillColor(CGColor(srgbRed: CGFloat(i % 5) / 5, green: CGFloat(i % 7) / 7, blue: 0.8, alpha: 0.8))
            ctx.fillEllipse(in: CGRect(x: 960 + cos(t * 1.3) * 800 - 60, y: 540 + sin(t * 1.7 + CGFloat(i)) * 450 - 60, width: 120, height: 120))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 60))
    }
    input.markAsFinished()
    await writer.finishWriting()

    // Add a spoken audio track so the audio path is exercised too.
    let speech = outDir.appendingPathComponent("speech.aiff")
    let say = Process()
    say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
    say.arguments = ["-o", speech.path, "Media processor self test. One, two, three, four, five, six."]
    try say.run()
    say.waitUntilExit()

    let composition = AVMutableComposition()
    let video = AVURLAsset(url: silent), audio = AVURLAsset(url: speech)
    let duration = try await video.load(.duration)
    if let track = try await video.loadTracks(withMediaType: .video).first {
        try composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)?
            .insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
    }
    if let track = try await audio.loadTracks(withMediaType: .audio).first {
        let audioDuration = try await audio.load(.duration)
        try composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)?
            .insertTimeRange(CMTimeRange(start: .zero, duration: min(duration, audioDuration)), of: track, at: .zero)
    }
    guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
        throw MediaError.failed("no export session")
    }
    try await export.export(to: url, as: .mov)
}

do {
    let source = outDir.appendingPathComponent("clip.mov")
    try await makeTestVideo(at: source)
    let info = try await VideoCompressor.info(url: source)
    check(info.width == 1920 && info.height == 1080 && info.hasAudio,
          "Source \(info.width)×\(info.height), \(String(format: "%.0f", info.frameRate)) fps, \(String(format: "%.1f", info.duration)) s, audio: \(info.hasAudio), \(kb(fileSize(source)))")

    var settings = VideoSettings()
    settings.resolution = .p720
    settings.maxFrameRate = 30
    let out1 = outDir.appendingPathComponent("clip-720-h264.mp4")
    let start = Date()
    try await VideoCompressor.compress(input: source, output: out1, settings: settings) { _ in }
    let info1 = try await VideoCompressor.info(url: out1)
    let plan = VideoCompressor.plan(for: info, settings: settings)
    check(info1.width == 1280 && info1.height == 720 && info1.hasAudio && abs(info1.frameRate - 30) < 1 && fileSize(out1) < fileSize(source),
          "H.264 720p30 → \(info1.width)×\(info1.height) @ \(String(format: "%.0f", info1.frameRate)) fps, \(kb(fileSize(out1))) (estimated \(kb(plan.estimatedBytes))) in \(String(format: "%.1f", Date().timeIntervalSince(start))) s")

    settings = VideoSettings()
    settings.codec = .hevc
    settings.resolution = .p480
    settings.quality = .small
    settings.removeAudio = true
    let out2 = outDir.appendingPathComponent("clip-480-hevc.mp4")
    try await VideoCompressor.compress(input: source, output: out2, settings: settings) { _ in }
    let info2 = try await VideoCompressor.info(url: out2)
    check(info2.height == 480 && !info2.hasAudio && fileSize(out2) < fileSize(out1),
          "HEVC 480p, no audio → \(info2.width)×\(info2.height), \(kb(fileSize(out2)))")

    // Cancellation must stop promptly and leave no partial file behind.
    let out3 = outDir.appendingPathComponent("clip-cancelled.mp4")
    let task = Task { try await VideoCompressor.compress(input: source, output: out3, settings: VideoSettings()) { _ in } }
    try await Task.sleep(nanoseconds: 150_000_000)
    task.cancel()
    var cancelled = false
    do { try await task.value } catch is CancellationError { cancelled = true } catch {}
    check(!FileManager.default.fileExists(atPath: out3.path) || !cancelled,
          cancelled ? "Cancel stops the job and removes the partial file" : "Cancel arrived after the job had already finished")
} catch {
    check(false, "video threw \(error)")
}

print(failures == 0 ? "\nAll checks passed. Output: \(outDir.path)" : "\n\(failures) check(s) FAILED")
exit(failures == 0 ? 0 : 1)
