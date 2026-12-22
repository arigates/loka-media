import AppKit
import MediaCore
import SwiftUI
import UniformTypeIdentifiers

enum Tool: String, CaseIterable, Identifiable {
    case images, video, pdf, imagesPDF, pdfImages, pdfUnlock, json, convert, background, watermark, annotate

    /// How the tools are grouped in the sidebar.
    static let sections: [(title: String, tools: [Tool])] = [
        ("Images", [.images, .convert, .background, .watermark, .annotate]),
        ("Video", [.video]),
        ("PDF", [.pdf, .imagesPDF, .pdfImages, .pdfUnlock]),
        ("Data", [.json]),
    ]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .images: return "Compress Images"
        case .video: return "Compress Video"
        case .pdf: return "Compress PDF"
        case .imagesPDF: return "Image to PDF"
        case .pdfImages: return "PDF to Image"
        case .pdfUnlock: return "Unlock PDF"
        case .json: return "JSON Tools"
        case .convert: return "Convert Format"
        case .background: return "Remove Background"
        case .watermark: return "Watermark"
        case .annotate: return "Edit Image"
        }
    }

    var symbol: String {
        switch self {
        case .images: return "photo.stack"
        case .video: return "film.stack"
        case .pdf: return "doc.zipper"
        case .imagesPDF: return "doc.text.image"
        case .pdfImages: return "doc.viewfinder"
        case .pdfUnlock: return "lock.open"
        case .json: return "curlybraces"
        case .convert: return "arrow.triangle.2.circlepath"
        case .background: return "person.and.background.dotted"
        case .watermark: return "seal"
        case .annotate: return "pencil.and.outline"
        }
    }

    /// Whether this tool can work on the given file.
    func accepts(_ url: URL) -> Bool {
        switch self {
        case .video: return Files.conforms(url, to: .movie)
        case .pdf, .pdfImages, .pdfUnlock: return Files.conforms(url, to: .pdf)
        case .json: return Files.conforms(url, to: .json)
        case .convert: return Files.conforms(url, to: .image) || Files.conforms(url, to: .movie)
        case .images, .imagesPDF, .background, .watermark, .annotate: return Files.conforms(url, to: .image)
        }
    }
}

/// Owns every tool's model and connects the tools to each other, so a result
/// from one can be handed straight to the next.
@MainActor
final class AppState: ObservableObject {
    @Published var tool: Tool? = .images

    // Models live here so each tool keeps its files and settings while you switch between them.
    let images = BatchImageModel(suffix: "-min")
    let watermark = BatchImageModel(suffix: "-watermarked", forWatermark: true)
    let cutout = BatchImageModel(suffix: "-no-bg", forBackgroundRemoval: true)
    let video = VideoModel()
    let convert = ConvertModel()
    let annotate = AnnotateModel()
    let pdf = PDFModel()
    let imagesPDF = ImagesToPDFModel()
    let pdfImages = PDFImagesModel()
    let pdfUnlock = UnlockPDFModel()
    let json = JSONModel()
    private var pasteMonitor: Any?

    init() {
        // ⌘V adds the copied image to the current tool. Text fields keep their normal paste.
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "v",
                  !(NSApp.keyWindow?.firstResponder is NSTextView)
            else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let tool = self.tool, tool != .video, tool != .json else { return false }
                if tool == .annotate, self.annotate.image != nil { return false }
                return self.paste(into: tool)
            }
            return handled ? nil : event
        }
    }

    /// Adds what is on the clipboard to a tool: image files copied in Finder, or
    /// image data copied from a browser, a screenshot or another app.
    @discardableResult
    func paste(into tool: Tool, from pasteboard: NSPasteboard = .general) -> Bool {
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !files.isEmpty, files.contains(where: tool.accepts) {
            deliver(files.filter(tool.accepts), to: tool)
            return true
        }
        guard tool != .video, tool != .pdf, tool != .pdfImages, tool != .pdfUnlock, tool != .json, let pasted = NSImage(pasteboard: pasteboard),
              let image = pasted.representations.compactMap({ ($0 as? NSBitmapImageRep)?.cgImage }).first
                ?? pasted.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            NSSound.beep()
            return false
        }
        // Copied pixels have no file yet: keep them as a lossless PNG in a scratch folder.
        var settings = ImageSettings()
        settings.pngLossy = false
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let url = Files.outputURL(for: Files.scratchFolder.appendingPathComponent("Pasted Image \(formatter.string(from: Date())).png"),
                                  destination: .folder(Files.scratchFolder), suffix: "", ext: "png", previous: nil)
        guard let data = try? ImageEngine.encode(image, format: .png, settings: settings),
              (try? data.write(to: url, options: .atomic)) != nil
        else {
            NSSound.beep()
            return false
        }
        deliver([url], to: tool)
        return true
    }

    /// Hands files to another tool and switches to it.
    func send(_ urls: [URL], to tool: Tool) {
        let usable = urls.filter(tool.accepts)
        guard !usable.isEmpty else { return }
        deliver(usable, to: tool)
        self.tool = tool
    }

    /// Handles a drop on a tool. Files the tool cannot use are not rejected:
    /// they go to the tool that can (a video dropped on an image tool opens Compress Video).
    @discardableResult
    func drop(_ urls: [URL], on tool: Tool) -> Bool {
        let images = Files.expand(urls, conformingTo: .image), videos = Files.expand(urls, conformingTo: .movie)
        let pdfs = Files.expand(urls, conformingTo: .pdf), jsons = Files.expand(urls, conformingTo: .json)
        let mine = (images + videos + pdfs + jsons).filter(tool.accepts)
        if !mine.isEmpty {
            deliver(mine, to: tool)
            return true
        }
        if !pdfs.isEmpty {
            send(pdfs, to: .pdf)
            return true
        }
        if !jsons.isEmpty {
            send(jsons, to: .json)
            return true
        }
        if !videos.isEmpty {
            send(videos, to: .video)
            return true
        }
        if !images.isEmpty {
            send(images, to: .images)
            return true
        }
        return false
    }

    private func deliver(_ urls: [URL], to tool: Tool) {
        switch tool {
        case .images: images.add(urls)
        case .video: video.add(urls)
        case .pdf: pdf.add(urls)
        case .imagesPDF: imagesPDF.add(urls)
        case .pdfImages: pdfImages.add(urls)
        case .pdfUnlock: pdfUnlock.add(urls)
        case .json:
            if let first = urls.first { json.open(first) }
        case .convert: convert.add(urls)
        case .background: cutout.add(urls)
        case .watermark: watermark.add(urls)
        case .annotate:
            if let first = urls.first { annotate.load(first) }
        }
    }
}

/// "Send To" menu: passes files on to any other tool that can use them.
/// Used in toolbars (all results) and in each file's context menu.
struct SendToMenu: View {
    @EnvironmentObject private var app: AppState
    let from: Tool
    let urls: [URL]

    var body: some View {
        let targets = Tool.allCases.filter { tool in tool != from && urls.contains(where: tool.accepts) }
        Menu {
            ForEach(targets) { tool in
                Button { app.send(urls, to: tool) } label: { Label(tool.title, systemImage: tool.symbol) }
            }
        } label: {
            Label("Send To", systemImage: "arrowshape.turn.up.right")
        }
        .help("Continue with these files in another tool")
    }
}
