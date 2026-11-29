import AppKit
import MediaCore
import SwiftUI

/// A queue of images plus the settings to process them with.
/// Used by both the Compress and the Watermark tools.
@MainActor
final class BatchImageModel: ObservableObject {
    struct Item: Identifiable {
        enum Status: Equatable {
            case pending, processing, done
            case failed(String)
        }

        let id = UUID()
        let url: URL
        var thumbnail: NSImage?
        var dimensions = ""
        var originalBytes: Int
        var outputBytes: Int?
        var outputURL: URL?
        var status: Status = .pending
    }

    @Published var items: [Item] = []
    @Published var settings = ImageSettings()
    @Published var watermark = WatermarkSettings()
    @Published var background = BackgroundRemovalSettings()
    @Published var destination = Destination.sameFolder
    @Published var suffix: String
    @Published var selection: UUID?
    @Published private(set) var isRunning = false

    init(suffix: String, forWatermark: Bool = false, forBackgroundRemoval: Bool = false) {
        self.suffix = suffix
        if forBackgroundRemoval {
            // PNG keeps the transparent background and loses nothing.
            settings.format = .png
            settings.pngLossy = false
            settings.quality = 0.9
        }
        if forWatermark {
            // Watermarking should not visibly degrade the picture.
            settings.quality = 0.9
            settings.pngLossy = false
        }
    }

    var selectedItem: Item? { items.first { $0.id == selection } ?? items.first }

    /// What to pass on to another tool: the processed file where there is one, otherwise the original.
    var resultURLs: [URL] { items.map { $0.outputURL ?? $0.url } }

    var summary: String {
        guard !items.isEmpty else { return "" }
        let count = "\(items.count) image\(items.count == 1 ? "" : "s")"
        let done = items.filter { $0.outputBytes != nil }
        guard !done.isEmpty else { return "\(count) · \(formatBytes(items.reduce(0) { $0 + $1.originalBytes }))" }
        let before = done.reduce(0) { $0 + $1.originalBytes }
        let after = done.reduce(0) { $0 + ($1.outputBytes ?? 0) }
        let percent = before > 0 ? Int((1 - Double(after) / Double(before)) * 100) : 0
        return "\(count) · \(formatBytes(before)) → \(formatBytes(after)) · saved \(max(0, percent))%"
    }

    func add(_ urls: [URL]) {
        let known = Set(items.map(\.url))
        for url in Files.expand(urls, conformingTo: .image) where !known.contains(url) {
            let item = Item(url: url, originalBytes: Files.size(of: url))
            items.append(item)
            let id = item.id
            Task.detached(priority: .utility) {
                let thumbnail = ImageEngine.loadImage(url: url, maxPixel: 128)
                let size = ImageEngine.pixelSize(of: url)
                await MainActor.run { [weak self] in
                    guard let self, let index = self.items.firstIndex(where: { $0.id == id }) else { return }
                    if let thumbnail {
                        self.items[index].thumbnail = NSImage(cgImage: thumbnail, size: .zero)
                    }
                    if let size { self.items[index].dimensions = "\(size.width) × \(size.height)" }
                }
            }
        }
        if selection == nil { selection = items.first?.id }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        if selection == id { selection = items.first?.id }
    }

    func clear() {
        items.removeAll()
        selection = nil
    }

    func run(useWatermark: Bool, removeBackground: Bool = false) {
        guard !isRunning, !items.isEmpty else { return }
        isRunning = true
        let settings = settings, destination = destination, suffix = suffix
        let mark = useWatermark ? watermark : nil
        let cut = removeBackground ? background : nil
        let jobs = items.map { (id: $0.id, url: $0.url, previous: $0.outputURL) }
        for index in items.indices { items[index].status = .processing }

        Task {
            // Leave a couple of cores free so the UI stays responsive.
            // Subject detection is already parallel internally, so run fewer of those at once.
            let limit = removeBackground ? 2 : max(2, ProcessInfo.processInfo.activeProcessorCount - 2)
            await withTaskGroup(of: (UUID, Result<(URL, Int), Error>).self) { group in
                var iterator = jobs.makeIterator()
                func enqueue() {
                    guard let job = iterator.next() else { return }
                    group.addTask {
                        (job.id, Self.process(url: job.url, settings: settings, watermark: mark, background: cut,
                                              destination: destination, suffix: suffix, previous: job.previous))
                    }
                }
                for _ in 0..<limit { enqueue() }
                for await (id, result) in group {
                    if let index = items.firstIndex(where: { $0.id == id }) {
                        switch result {
                        case .success(let (url, bytes)):
                            items[index].outputURL = url
                            items[index].outputBytes = bytes
                            items[index].status = .done
                        case .failure(let error):
                            items[index].status = .failed(error.localizedDescription)
                        }
                    }
                    enqueue()
                }
            }
            isRunning = false
        }
    }

    private nonisolated static func process(url: URL, settings: ImageSettings, watermark: WatermarkSettings?,
                                            background: BackgroundRemovalSettings?,
                                            destination: Destination, suffix: String, previous: URL?) -> Result<(URL, Int), Error> {
        Result {
            let output = try ImageEngine.process(url: url, settings: settings, watermark: watermark, background: background)
            let target = Files.outputURL(for: url, destination: destination, suffix: suffix,
                                         ext: output.fileExtension, previous: previous)
            try output.data.write(to: target, options: .atomic)
            return (target, output.data.count)
        }
    }
}
