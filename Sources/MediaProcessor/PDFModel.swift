import AppKit
import MediaCore
import SwiftUI

@MainActor
final class PDFModel: ObservableObject {
    struct Item: Identifiable {
        enum Status: Equatable {
            case pending, processing, done
            case skipped(String)
            case failed(String)
        }

        let id = UUID()
        let url: URL
        var thumbnail: NSImage?
        var pages: Int?
        var originalBytes: Int
        var outputBytes: Int?
        var outputURL: URL?
        var status: Status = .pending
    }

    @Published var items: [Item] = []
    @Published var settings = PDFSettings()
    @Published var destination = Destination.sameFolder
    @Published var suffix = "-compressed"
    @Published var selection: UUID?
    @Published private(set) var isRunning = false

    var summary: String {
        guard !items.isEmpty else { return "" }
        let count = "\(items.count) PDF\(items.count == 1 ? "" : "s")"
        let done = items.filter { $0.outputBytes != nil }
        guard !done.isEmpty else { return "\(count) · \(formatBytes(items.reduce(0) { $0 + $1.originalBytes }))" }
        let before = done.reduce(0) { $0 + $1.originalBytes }
        let after = done.reduce(0) { $0 + ($1.outputBytes ?? 0) }
        let percent = before > 0 ? Int((1 - Double(after) / Double(before)) * 100) : 0
        return "\(count) · \(formatBytes(before)) → \(formatBytes(after)) · saved \(max(0, percent))%"
    }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url))
        for url in Files.expand(urls, conformingTo: .pdf) where !known.contains(url) {
            let item = Item(url: url, originalBytes: Files.size(of: url))
            items.append(item)
            let id = item.id
            Task {
                let (pages, page) = await Task.detached(priority: .utility) {
                    (PDFCompressor.pageCount(of: url), PDFCompressor.thumbnail(of: url, maxPixel: 128))
                }.value
                guard let index = items.firstIndex(where: { $0.id == id }) else { return }
                items[index].pages = pages
                if let page { items[index].thumbnail = NSImage(cgImage: page, size: .zero) }
                if pages == nil { items[index].status = .failed("Could not open this PDF") }
            }
        }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
    }

    func clear() {
        items.removeAll()
    }

    func start() {
        guard !isRunning, !items.isEmpty else { return }
        isRunning = true
        let settings = settings, destination = destination, suffix = suffix
        let jobs = items.map { (id: $0.id, url: $0.url, previous: $0.outputURL) }
        for index in items.indices { items[index].status = .processing }

        Task {
            // One at a time: each PDF is quick, and PDFKit is happiest that way.
            for job in jobs {
                guard items.contains(where: { $0.id == job.id }) else { continue }
                let target = Files.outputURL(for: job.url, destination: destination, suffix: suffix, ext: "pdf", previous: job.previous)
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try PDFCompressor.compress(input: job.url, output: target, settings: settings) }
                }.value
                guard let index = items.firstIndex(where: { $0.id == job.id }) else { continue }
                switch result {
                case .success(let output) where output.alreadyOptimised:
                    items[index].status = .skipped("Already as small as it gets")
                case .success(let output):
                    items[index].outputURL = target
                    items[index].outputBytes = output.bytes
                    items[index].status = .done
                case .failure(let error):
                    items[index].status = .failed(error.localizedDescription)
                }
            }
            isRunning = false
        }
    }
}
