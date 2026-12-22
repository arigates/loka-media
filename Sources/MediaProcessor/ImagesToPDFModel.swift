import AppKit
import MediaCore
import SwiftUI

/// A list of pictures, in page order, and the settings to turn them into PDFs.
@MainActor
final class ImagesToPDFModel: ObservableObject {
    struct Item: Identifiable {
        let id = UUID()
        let url: URL
        var thumbnail: NSImage?
        var dimensions = ""
        var bytes: Int
        /// This picture's own PDF, when making one PDF per image.
        var outputURL: URL?
        var failure: String?
    }

    enum State: Equatable {
        case idle
        case running(Double)
        case done(String)
        case failed(String)
    }

    @Published var items: [Item] = []
    @Published var settings = ImagePDFSettings()
    /// One PDF holding every picture, or one PDF for each picture.
    @Published var combine = true
    /// File name for the combined PDF. Empty uses `defaultName`.
    @Published var name = ""
    @Published var destination = Destination.sameFolder
    @Published var suffix = ""
    @Published var selection: UUID?
    @Published private(set) var state = State.idle
    /// The combined PDF from the last run.
    @Published private(set) var combinedURL: URL?
    private var worker: Task<Void, Never>?

    var isRunning: Bool {
        if case .running = state { return true }
        return false
    }

    /// The first picture's name, so a single scan called "Receipt" becomes "Receipt.pdf".
    var defaultName: String { items.first?.url.deletingPathExtension().lastPathComponent ?? "Images" }

    var summary: String {
        guard !items.isEmpty else { return "" }
        return "\(items.count) image\(items.count == 1 ? "" : "s") · \(formatBytes(items.reduce(0) { $0 + $1.bytes }))"
    }

    /// The PDFs made by the last run, for passing on to another tool.
    var resultURLs: [URL] {
        let separate = items.compactMap(\.outputURL)
        return separate.isEmpty ? [combinedURL].compactMap { $0 } : separate
    }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url))
        for url in Files.expand(urls, conformingTo: .image) where !known.contains(url) {
            let item = Item(url: url, bytes: Files.size(of: url))
            items.append(item)
            let id = item.id
            Task.detached(priority: .utility) {
                let thumbnail = ImageEngine.loadImage(url: url, maxPixel: 128)
                let size = ImageEngine.pixelSize(of: url)
                await MainActor.run { [weak self] in
                    guard let self, let index = self.items.firstIndex(where: { $0.id == id }) else { return }
                    if let thumbnail { self.items[index].thumbnail = NSImage(cgImage: thumbnail, size: .zero) }
                    if let size { self.items[index].dimensions = "\(size.width) × \(size.height)" }
                }
            }
        }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
    }

    /// Moves one picture a page earlier (-1) or later (+1).
    func shift(_ id: UUID, by step: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }), items.indices.contains(index + step) else { return }
        items.swapAt(index, index + step)
    }

    func sortByName() {
        items.sort { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }
    }

    func clear() {
        items.removeAll()
        combinedURL = nil
        state = .idle
    }

    func cancel() {
        worker?.cancel()
    }

    func start() {
        guard !isRunning, !items.isEmpty else { return }
        state = .running(0)
        for index in items.indices { items[index].failure = nil }
        let settings = settings, destination = destination

        if combine {
            // Characters a file name cannot hold are replaced; a typed ".pdf" is not doubled.
            var base = name.trimmingCharacters(in: .whitespaces)
            if base.lowercased().hasSuffix(".pdf") { base = String(base.dropLast(4)) }
            base = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            if base.isEmpty { base = defaultName }
            // The extra extension keeps a dot in the chosen name ("Report v1.2") from being cut off.
            let stand = items[0].url.deletingLastPathComponent().appendingPathComponent(base).appendingPathExtension("image")
            let target = Files.outputURL(for: stand, destination: destination, suffix: "", ext: "pdf", previous: combinedURL)
            let urls = items.map(\.url)
            for index in items.indices { items[index].outputURL = nil }
            worker = Task {
                let task = Task.detached(priority: .userInitiated) {
                    Result {
                        try ImagesToPDF.write(images: urls, to: target, settings: settings,
                                              progress: { value in Task { @MainActor [weak self] in self?.setProgress(value) } },
                                              isCancelled: { Task.isCancelled })
                    }
                }
                switch await withTaskCancellationHandler(operation: { await task.value }, onCancel: { task.cancel() }) {
                case .success(let pages):
                    combinedURL = target
                    state = .done("\(target.lastPathComponent) · \(pages) page\(pages == 1 ? "" : "s") · \(formatBytes(Files.size(of: target)))")
                case .failure(let error):
                    state = error is CancellationError ? .idle : .failed(error.localizedDescription)
                }
            }
            return
        }

        let suffix = suffix
        let jobs = items.map { (id: $0.id, url: $0.url, previous: $0.outputURL) }
        combinedURL = nil
        worker = Task {
            var made = 0, bytes = 0, failed = 0
            for (step, job) in jobs.enumerated() {
                guard !Task.isCancelled else { break }
                let target = Files.outputURL(for: job.url, destination: destination, suffix: suffix, ext: "pdf", previous: job.previous)
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try ImagesToPDF.write(images: [job.url], to: target, settings: settings) }
                }.value
                if let index = items.firstIndex(where: { $0.id == job.id }) {
                    switch result {
                    case .success:
                        items[index].outputURL = target
                        made += 1
                        bytes += Files.size(of: target)
                    case .failure(let error):
                        items[index].failure = error.localizedDescription
                        failed += 1
                    }
                }
                state = .running(Double(step + 1) / Double(jobs.count))
            }
            if made == 0 {
                state = failed > 0 ? .failed("No PDF could be created") : .idle
            } else {
                state = .done("\(made) PDF\(made == 1 ? "" : "s") · \(formatBytes(bytes))" + (failed > 0 ? " · \(failed) failed" : ""))
            }
        }
    }

    private func setProgress(_ value: Double) {
        if case .running(let current) = state, value > current { state = .running(value) }
    }
}
